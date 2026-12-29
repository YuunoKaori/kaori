import 'package:flutter/material.dart';

import 'package:aniku/core/account/account_service.dart';

/// Forces a Google-only account to add a password (so the account
/// survives if Google sign-in ever fails). Non-dismissible: the app
/// gate shows it again on the next launch until set. Returns true
/// when the password was saved.
Future<bool> showSetPasswordDialog(
  BuildContext context, {
  bool forced = true,
}) async {
  var password = '';
  var confirm = '';
  var error = '';
  var saving = false;
  final result = await showDialog<bool>(
    context: context,
    barrierDismissible: !forced,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setDialogState) => AlertDialog(
        title: const Text('Protege tu cuenta'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Tu cuenta entró con Google y aún no tiene contraseña. '
              'Agrega una para poder entrar también con tu correo si '
              'Google llega a fallar.',
            ),
            const SizedBox(height: 14),
            TextField(
              obscureText: true,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Nueva contraseña',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => password = v,
            ),
            const SizedBox(height: 10),
            TextField(
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Confirma la contraseña',
                border: OutlineInputBorder(),
              ),
              onChanged: (v) => confirm = v,
              onSubmitted: (_) async {
                // Fall through to the button handler below via tap.
              },
            ),
            if (error.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(error, style: const TextStyle(color: Colors.redAccent)),
            ],
          ],
        ),
        actions: [
          FilledButton(
            onPressed: saving
                ? null
                : () async {
                    final p = password;
                    final c = confirm;
                    String? err;
                    if (p.length < 6) {
                      err = 'La contraseña necesita al menos 6 caracteres.';
                    } else if (p != c) {
                      err = 'Las contraseñas no coinciden.';
                    }
                    if (err != null) {
                      setDialogState(() => error = err ?? '');
                      return;
                    }
                    setDialogState(() {
                      saving = true;
                      error = '';
                    });
                    final res = await AccountService.instance
                        .setAccountPassword(p);
                    if (!ctx.mounted) return;
                    if (res == null) {
                      Navigator.pop(ctx, true);
                    } else {
                      setDialogState(() {
                        saving = false;
                        error = res;
                      });
                    }
                  },
            child: saving
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Agregar contraseña'),
          ),
        ],
      ),
    ),
  );
  return result ?? false;
}
