import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../data/aus_sync.dart';
import '../data/student_login.dart';
import '../logic/campus.dart';
import '../theme.dart';
import '../widgets/app_icon.dart';
import 'aus_login_screen.dart';

/// Pops true when the student proved the AUS portal in the in-app WebView.
typedef AusVerification =
    Future<bool?> Function(String rollNumber, String password);

/// Firebase signs a new user in before their profile has been imported.
/// Keep the form (including errors and progress) mounted until both finish.
class LoginGate extends StatefulWidget {
  const LoginGate({
    super.key,
    required this.userIds,
    required this.signIn,
    required this.home,
    required this.loading,
  });

  final Stream<String?> userIds;
  final Future<void> Function(LoginRequest) signIn;
  final Widget home;
  final Widget loading;

  @override
  State<LoginGate> createState() => _LoginGateState();
}

class _LoginGateState extends State<LoginGate> {
  bool _importing = false;

  Future<void> _submit(LoginRequest request) async {
    if (_importing) return;
    setState(() => _importing = true);
    try {
      await widget.signIn(request);
    } finally {
      if (mounted) setState(() => _importing = false);
    }
  }

  @override
  Widget build(BuildContext context) => StreamBuilder<String?>(
    stream: widget.userIds,
    builder: (context, snapshot) {
      if (snapshot.connectionState == ConnectionState.waiting) {
        return widget.loading;
      }
      if (_importing || snapshot.data == null) {
        return SignInScreen(signIn: _submit);
      }
      return KeyedSubtree(key: ValueKey(snapshot.data), child: widget.home);
    },
  );
}

class SignInScreen extends StatefulWidget {
  const SignInScreen({super.key, required this.signIn, this.verifyAus});

  final Future<void> Function(LoginRequest) signIn;
  final AusVerification? verifyAus;

  @override
  State<SignInScreen> createState() => _SignInScreenState();
}

class _SignInScreenState extends State<SignInScreen> {
  final _id = TextEditingController();
  final _password = TextEditingController();
  final _form = GlobalKey<FormState>();
  bool _obscure = true;
  bool _busy = false;
  String? _error;

  Campus? get _campus => detectCampus(_id.text) ?? fallbackCampus(_id.text);

  @override
  void dispose() {
    _id.dispose();
    _password.dispose();
    super.dispose();
  }

  void _clearPassword() {
    _password.clear();
    _obscure = true;
    _error = null;
  }

  Future<void> _submit() async {
    if (_busy || !_form.currentState!.validate()) return;
    final id = _id.text.trim().toUpperCase();
    final campus = _campus;
    if (campus == null) {
      setState(() => _error = 'Handy does not recognise this college from your student ID.');
      return;
    }
    final request = LoginRequest.college(
      id: id,
      college: campus,
      password: _password.text,
    );
    FocusScope.of(context).unfocus();
    setState(() {
      _busy = true;
      _error = null;
      _obscure = true;
    });
    try {
      try {
        await widget.signIn(request);
      } on AusAuthException catch (e) {
        // The headless WebView cannot tap Cloudflare's interactive check on a
        // fresh phone. Show the real portal inside the app once, then retry:
        // the WebView session lets the second call import without logging in
        // again.
        if (e.code == 'interaction_required' &&
            campus.usesWebViewLogin) {
          if (!mounted) return;
          final verifyAus = widget.verifyAus;
          final navigator = Navigator.of(context);
          final result = verifyAus != null
              ? await verifyAus(id, _password.text)
              : await navigator.push<bool>(
                  MaterialPageRoute(
                    builder: (_) => AusLoginScreen(
                      rollNumber: id,
                      password: _password.text,
                    ),
                  ),
                );
          if (!mounted) return;
          if (result != true) {
            throw const AusAuthException(
              'cancelled',
              'Verification was cancelled. Sign in again to finish setting up your profile.',
            );
          }
          await widget.signIn(request);
        } else {
          rethrow;
        }
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = loginError(e);
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final campus = _campus;
    return Scaffold(
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Form(
                key: _form,
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Center(
                      child: Container(
                        height: 72,
                        width: 72,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          gradient: const LinearGradient(
                            colors: [
                              HandyColors.orange,
                              HandyColors.orangeDeep,
                            ],
                          ),
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: const Text(
                          'H',
                          style: TextStyle(
                            fontSize: 36,
                            fontWeight: FontWeight.w800,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Handy',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.headlineMedium,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Sign in with Campus Connect. Handy will set up your profile and sync your attendance here.',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyMedium,
                    ),
                    const SizedBox(height: 28),
                    TextFormField(
                      controller: _id,
                      enabled: !_busy,
                      textCapitalization: TextCapitalization.characters,
                      autocorrect: false,
                      textInputAction: TextInputAction.next,
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(
                          RegExp('[a-zA-Z0-9-]'),
                        ),
                        TextInputFormatter.withFunction(
                          (_, next) =>
                              next.copyWith(text: next.text.toUpperCase()),
                        ),
                      ],
                      decoration: InputDecoration(
                        labelText: 'Roll number or admission ID',
                      ),
                      validator: (text) => (text?.trim().length ?? 0) < 5
                          ? 'Enter your full student ID.'
                          : null,
                      onChanged: (_) => _clearPassword(),
                    ),
                    if (campus != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        'College: ${campus.label}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                    const SizedBox(height: 12),
                    TextFormField(
                      controller: _password,
                      enabled: !_busy,
                      autocorrect: false,
                      enableSuggestions: false,
                      obscureText: _obscure,
                      textInputAction: TextInputAction.done,
                      onFieldSubmitted: (_) => _submit(),
                      validator: (text) =>
                          (text ?? '').isEmpty ? 'Enter your password.' : null,
                      decoration: InputDecoration(
                        labelText: 'College portal password',
                        suffixIcon: IconButton(
                          onPressed: _busy
                              ? null
                              : () => setState(() => _obscure = !_obscure),
                          icon: AppIcon(
                            _obscure
                                ? HugeIcons.strokeRoundedView
                                : HugeIcons.strokeRoundedViewOff,
                            size: 20,
                          ),
                          tooltip: _obscure ? 'Show password' : 'Hide password',
                        ),
                      ),
                    ),
                    if (_error != null) ...[
                      const SizedBox(height: 14),
                      Semantics(
                        liveRegion: true,
                        child: Text(
                          _error!,
                          style: TextStyle(color: theme.colorScheme.error),
                        ),
                      ),
                    ],
                    const SizedBox(height: 22),
                    FilledButton(
                      onPressed: _busy ? null : _submit,
                      child: _busy
                          ? Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                const SizedBox.square(
                                  dimension: 17,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Text(
                                  'Syncing your profile…',
                                ),
                              ],
                            )
                          : Text('Sign in and sync'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
