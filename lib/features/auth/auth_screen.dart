/// Sign in / sign up / stay local — the identity entry point P3 needs before
/// any cloud sync can happen.
///
/// Nothing here talks to Firebase directly: it goes through [AuthService], which
/// is null when Firebase could not start, in which case the screen explains that
/// the app is local-only.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/providers.dart';

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  bool _busy = false;
  String? _error;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action, String label) async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      await action();
      if (mounted) {
        setState(() => _busy = false);
        context.pop();
      }
    } catch (e) {
      setState(() {
        _busy = false;
        _error = '$label failed: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final auth = ref.watch(authServiceProvider);

    return Scaffold(
      appBar: AppBar(title: const Text('Sign in')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (auth == null)
            const Text(
              'Firebase is unavailable in this build, so the app stays local-only '
              '(watchlist and progress live on this device).',
              style: TextStyle(color: kTextMuted),
            )
          else ...[
            const Text(
              'Sign in to share profiles, watchlist and progress with the '
              'TMovies Android and web apps.',
              style: TextStyle(color: kTextMuted, fontSize: 13),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _email,
              keyboardType: TextInputType.emailAddress,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: 'Email',
                filled: true,
                fillColor: kBackgroundCard,
                border: OutlineInputBorder(borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _password,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                filled: true,
                fillColor: kBackgroundCard,
                border: OutlineInputBorder(borderSide: BorderSide.none),
              ),
            ),
            const SizedBox(height: 16),
            Row(
              children: [
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: kPrimaryAccent),
                  onPressed: _busy
                      ? null
                      : () => _run(
                          () => auth.signIn(_email.text, _password.text),
                          'Sign in'),
                  child: const Text('Sign in'),
                ),
                const SizedBox(width: 10),
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _run(
                          () => auth.signUp(_email.text, _password.text),
                          'Sign up'),
                  child: const Text('Create account'),
                ),
              ],
            ),
            const SizedBox(height: 8),
            TextButton(
              onPressed: _busy
                  ? null
                  : () => _run(auth.signInAnonymously, 'Anonymous sign in'),
              child: const Text('Continue anonymously (local only)'),
            ),
            if (_busy) const LinearProgressIndicator(),
            if (_error != null) ...[
              const SizedBox(height: 12),
              Text(_error!, style: const TextStyle(color: Colors.redAccent)),
            ],
          ],
        ],
      ),
    );
  }
}
