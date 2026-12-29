import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';
import 'package:aniku/shared/widgets/kaori_icon.dart';

/// The sign-in form used by BOTH the first-run wizard and the Settings →
/// "Iniciar sesión" page: one single flow.
///
/// Users can continue with Google (their own account, exchanged through
/// Supabase) or with email + password. Their lists live in the Supabase
/// database under their own user row — the developer administers the
/// project from its dashboard, users never touch any console.
/// [onFinished] fires once a session exists (or when the user skips).
class SignInView extends StatefulWidget {
  final VoidCallback onFinished;

  const SignInView({super.key, required this.onFinished});

  @override
  State<SignInView> createState() => _SignInViewState();
}

class _SignInViewState extends State<SignInView> {
  final TextEditingController _email = TextEditingController();
  final TextEditingController _password = TextEditingController();
  final TextEditingController _username = TextEditingController();

  bool _register = false;
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _username.dispose();
    super.dispose();
  }

  Future<void> _google() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final error = await AccountService.instance.signInWithGoogle();
    if (!mounted) return;
    // A live session always wins, even if a secondary step reported noise.
    if (AccountService.instance.currentUser != null) {
      widget.onFinished();
      return;
    }
    setState(() {
      _busy = false;
      // Null error without a session = user cancelled the picker.
      _error = error;
    });
  }

  Future<void> _emailSubmit() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
    });
    final service = AccountService.instance;
    final error = _register
        ? await service.signUp(
            email: _email.text.trim(),
            password: _password.text,
            username: _username.text.trim().isEmpty
                ? _email.text.split('@').first
                : _username.text.trim(),
          )
        : await service.signIn(
            email: _email.text.trim(),
            password: _password.text,
          );
    if (!mounted) return;
    if (error == null && service.currentUser != null) {
      widget.onFinished();
      return;
    }
    setState(() {
      _busy = false;
      _error = error ?? 'Revisa tus datos e inténtalo de nuevo.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'Iniciar sesión',
                  style: TextStyle(fontSize: 26, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 6),
                Text(
                  'Guarda tus listas (favoritos, por ver, vistas) en la nube '
                  'con tu cuenta. Sin cuenta sigues viendo todo, pero tus '
                  'listas quedan solo en este dispositivo.',
                  style: TextStyle(
                    fontSize: 15,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
                const SizedBox(height: 20),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _google,
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                  icon: const KaoriIcon(KaoriIconKind.google, size: 26),
                  label: const Text('Continuar con Google'),
                ),
                const SizedBox(height: 16),
                Row(
                  children: [
                    const Expanded(child: Divider()),
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 12),
                      child: Text(
                        'o con email',
                        style: TextStyle(color: scheme.onSurfaceVariant),
                      ),
                    ),
                    const Expanded(child: Divider()),
                  ],
                ),
                const SizedBox(height: 16),
                if (_register) ...[
                  TextField(
                    controller: _username,
                    decoration: const InputDecoration(
                      labelText: 'Nombre de usuario',
                    ),
                  ),
                  const SizedBox(height: 12),
                ],
                TextField(
                  controller: _email,
                  keyboardType: TextInputType.emailAddress,
                  decoration: const InputDecoration(labelText: 'Email'),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: _password,
                  obscureText: true,
                  decoration: const InputDecoration(labelText: 'Contraseña'),
                ),
                if (_error != null) ...[
                  const SizedBox(height: 12),
                  Text(
                    _error!,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: scheme.error),
                  ),
                ],
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: _busy ? null : _emailSubmit,
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(vertical: 15),
                  ),
                  child: _busy
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : Text(_register ? 'Crear cuenta' : 'Iniciar sesión'),
                ),
                TextButton(
                  onPressed: () => setState(() => _register = !_register),
                  child: Text(
                    _register
                        ? '¿Ya tienes cuenta? Inicia sesión'
                        : '¿No tienes cuenta? Regístrate',
                  ),
                ),
                TextButton(
                  onPressed: widget.onFinished,
                  child: Text(
                    'Ahora no, luego',
                    style: TextStyle(color: scheme.onSurfaceVariant),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
