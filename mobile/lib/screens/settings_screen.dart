import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';

import '../data/repository.dart';
import '../data/settings.dart';
import '../main.dart';
import '../theme.dart';
import 'widget_settings_screen.dart';
import '../widgets/app_icon.dart';
import '../widgets/update_sheet.dart';

/// Appearance and account. The two things a student can actually change —
/// everything else in Handy comes from the college's record.
class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListenableBuilder(
        listenable: settings,
        builder: (context, _) => ListView(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 32),
          children: [
            Text('YOUR NAME', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 10),
            const Card(
              child: Padding(
                padding: EdgeInsets.all(16),
                child: _PreferredNameField(),
              ),
            ),
            const SizedBox(height: 22),

            Text('APPEARANCE', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 10),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(6),
                child: Column(
                  children: ThemeMode.values.map((mode) {
                    return RadioListTile<ThemeMode>(
                      value: mode,
                      groupValue: settings.themeMode,
                      onChanged: (v) => settings.setThemeMode(v!),
                      title: Text(switch (mode) {
                        ThemeMode.system => 'Match my phone',
                        ThemeMode.light => 'Light',
                        ThemeMode.dark => 'Dark',
                      }),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),

            const SizedBox(height: 22),
            Text('ACCENT', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 10),
            Card(
              child: Padding(
                padding: const EdgeInsets.all(18),
                child: Wrap(
                  spacing: 14,
                  runSpacing: 14,
                  children: AccentChoice.values.map((choice) {
                    final selected = choice == settings.accent;
                    return GestureDetector(
                      onTap: () => settings.setAccent(choice),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AnimatedContainer(
                            duration: const Duration(milliseconds: 180),
                            width: 46,
                            height: 46,
                            decoration: BoxDecoration(
                              color: choice.colour,
                              shape: BoxShape.circle,
                              border: Border.all(
                                // The ring, not a tick inside the swatch: the
                                // colour is the thing being chosen and
                                // shouldn't have a mark painted over it.
                                color: selected
                                    ? Theme.of(context).colorScheme.onSurface
                                    : Colors.transparent,
                                width: 2.5,
                              ),
                            ),
                            child: selected
                                ? AppIcon(
                                    HugeIcons.strokeRoundedTick02,
                                    color: Colors.white,
                                    size: 20,
                                  )
                                : null,
                          ),
                          const SizedBox(height: 6),
                          Text(
                            choice.label,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ],
                      ),
                    );
                  }).toList(),
                ),
              ),
            ),

            const SizedBox(height: 22),
            Text('WIDGETS', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 10),
            Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const WidgetSettingsScreen(),
                  ),
                ),
                child: const Padding(
                  padding: EdgeInsets.all(18),
                  child: Row(
                    children: [
                      AppIcon(
                        HugeIcons.strokeRoundedDashboardSquare01,
                        size: 19,
                      ),
                      SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          'Home-screen widgets',
                          style: TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      AppIcon(HugeIcons.strokeRoundedArrowRight01, size: 20),
                    ],
                  ),
                ),
              ),
            ),

            const SizedBox(height: 22),
            Text('APP UPDATES', style: Theme.of(context).textTheme.labelSmall),
            const SizedBox(height: 10),
            Card(
              child: InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => _checkForUpdates(context),
                child: Padding(
                  padding: const EdgeInsets.all(18),
                  child: Row(
                    children: [
                      const AppIcon(
                        HugeIcons.strokeRoundedDownload01,
                        size: 20,
                      ),
                      const SizedBox(width: 14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text(
                              'Check for updates',
                              style: TextStyle(fontWeight: FontWeight.w600),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              handyVersion.isEmpty
                                  ? 'Tap to check'
                                  : 'Version $handyVersion',
                              style: const TextStyle(fontSize: 12.5),
                            ),
                          ],
                        ),
                      ),
                      const AppIcon(
                        HugeIcons.strokeRoundedArrowRight01,
                        size: 20,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  static Future<void> _checkForUpdates(BuildContext context) async {
    final messenger = ScaffoldMessenger.of(context);
    messenger.showSnackBar(
      const SnackBar(
        content: Row(
          children: [
            SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(
                strokeWidth: 2,
                color: Colors.white,
              ),
            ),
            SizedBox(width: 12),
            Text('Checking for updates...'),
          ],
        ),
        duration: Duration(seconds: 2),
      ),
    );

    final update = await updates.check(ignoreDismissed: true);
    if (!context.mounted) return;

    messenger.hideCurrentSnackBar();

    if (update != null) {
      await showUpdateSheet(context, update);
    } else {
      messenger.showSnackBar(
        SnackBar(
          content: Text('Handy is up to date ($handyVersion)'),
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }
}

/// Changing the password of the account you're already signed into.
///
/// The only way a Handy password ever changes: accounts use synthetic
/// `<roll>@handy.local` addresses, which cannot receive a reset email, so
/// there is no "forgot password" flow to fall back on. The copy says so
/// rather than letting a student find out the hard way.
class _PreferredNameField extends StatefulWidget {
  const _PreferredNameField();

  @override
  State<_PreferredNameField> createState() => _PreferredNameFieldState();
}

class _PreferredNameFieldState extends State<_PreferredNameField> {
  late final TextEditingController _controller = TextEditingController(
    text: settings.preferredName,
  );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        TextField(
          controller: _controller,
          textCapitalization: TextCapitalization.words,
          maxLength: 20,
          decoration: const InputDecoration(
            labelText: 'Preferred name',
            hintText: 'Pardhu',
            counterText: '',
          ),
          onChanged: settings.setPreferredName,
        ),
        const SizedBox(height: 8),
        Text(
          'Used to greet you on the home screen. Leave it empty to use the name '
          'the college has on file.',
          style: Theme.of(context).textTheme.bodySmall,
        ),
      ],
    );
  }
}
