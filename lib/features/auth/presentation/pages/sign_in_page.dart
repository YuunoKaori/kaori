import 'package:flutter/material.dart';

import '../widgets/sign_in_view.dart';

/// Login page pushed from Settings ("Iniciar sesión") and anywhere else the
/// user can log in while browsing. Uses the exact same [SignInView] as the
/// first-run wizard — the flow that already works — and pops itself once a
/// session is live.
class SignInPage extends StatelessWidget {
  const SignInPage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Iniciar sesión')),
      body: SignInView(onFinished: () => Navigator.of(context).pop()),
    );
  }
}
