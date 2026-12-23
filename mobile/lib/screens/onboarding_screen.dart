import 'package:flutter/material.dart';

import '../widgets/app_icon.dart';

/// Optional tour accessible from sign-in and Profile.
class OnboardingScreen extends StatefulWidget {
  const OnboardingScreen({super.key});

  @override
  State<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _Page {
  const _Page({
    required this.icon,
    required this.title,
    required this.body,
    this.footnote,
  });

  final List<List<dynamic>> icon;
  final String title;
  final String body;
  final String? footnote;
}

const _pages = <_Page>[
  _Page(
    icon: HugeIcons.strokeRoundedPieChart,
    title: 'Your attendance,\nactually answered',
    body:
        'Not just a percentage. How many classes you can still miss, and — if you '
        'have already slipped — how many you would have to attend in a row to get '
        'back above the line.',
  ),
  _Page(
    icon: HugeIcons.strokeRoundedGlobe02,
    title: 'Sign in on your phone',
    body:
        'Enter your college ID and Campus Connect password. Handy creates your profile, '
        'loads attendance and fetches your timetable when your college publishes one.',
    footnote:
        'To check for changes, tap Sync now on the Home attendance card or pull down.',
  ),
  _Page(
    icon: HugeIcons.strokeRoundedCalendar01,
    title: 'Plan around it',
    body:
        'Your timetable on the home screen, a reminder before each class, '
        'deadlines shown against the days they actually collide with, and notes '
        'your class rep posts for the subject.',
  ),
  _Page(
    icon: HugeIcons.strokeRoundedNote01,
    title: 'How sync works',
    body:
        'Handy connects to Aditya University directly from your phone. If the college asks '
        'for a verification check, complete it inside Handy. AEC, ACET and AGBS sign-ins '
        'go through Handy’s verification service.',
    footnote:
        'Your college password is saved in secure storage on this phone for automatic sync. '
        'Signing out removes it.',
  ),
];

class _OnboardingScreenState extends State<OnboardingScreen> {
  final _controller = PageController();
  int _index = 0;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _finish() => Navigator.of(context).pop();

  void _next() {
    if (_index >= _pages.length - 1) {
      _finish();
      return;
    }
    _controller.nextPage(
      duration: const Duration(milliseconds: 280),
      curve: Curves.easeOutCubic,
    );
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final last = _index == _pages.length - 1;

    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(0, 8, 8, 0),
                child: TextButton(
                  onPressed: _finish,
                  child: const Text('Close'),
                ),
              ),
            ),

            Expanded(
              child: PageView.builder(
                controller: _controller,
                itemCount: _pages.length,
                onPageChanged: (i) => setState(() => _index = i),
                itemBuilder: (context, i) => _PageView(page: _pages[i]),
              ),
            ),

            Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
              child: Column(
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: List.generate(_pages.length, (i) {
                      final active = i == _index;
                      return AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        margin: const EdgeInsets.symmetric(horizontal: 3),
                        height: 6,
                        // The current page is a bar rather than a bigger dot:
                        // position in a sequence is length, not size.
                        width: active ? 22 : 6,
                        decoration: BoxDecoration(
                          color: active
                              ? scheme.primary
                              : scheme.onSurface.withValues(alpha: 0.18),
                          borderRadius: BorderRadius.circular(999),
                        ),
                      );
                    }),
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      onPressed: _next,
                      child: Text(last ? 'Done' : 'Next'),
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

class _PageView extends StatelessWidget {
  const _PageView({required this.page});

  final _Page page;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;

    return SingleChildScrollView(
      padding: const EdgeInsets.symmetric(horizontal: 28),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const SizedBox(height: 24),
          Container(
            width: 72,
            height: 72,
            decoration: BoxDecoration(
              color: scheme.primary.withValues(alpha: 0.12),
              borderRadius: BorderRadius.circular(24),
            ),
            child: Center(
              child: AppIcon(page.icon, size: 32, color: scheme.primary),
            ),
          ),
          const SizedBox(height: 28),
          Text(
            page.title,
            style: Theme.of(
              context,
            ).textTheme.headlineMedium?.copyWith(height: 1.15),
          ),
          const SizedBox(height: 14),
          Text(
            page.body,
            style: Theme.of(
              context,
            ).textTheme.bodyMedium?.copyWith(height: 1.55),
          ),
          if (page.footnote != null) ...[
            const SizedBox(height: 20),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: scheme.primary.withValues(alpha: 0.07),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(
                  color: scheme.primary.withValues(alpha: 0.25),
                ),
              ),
              child: Text(
                page.footnote!,
                style: Theme.of(
                  context,
                ).textTheme.bodySmall?.copyWith(height: 1.5),
              ),
            ),
          ],
          const SizedBox(height: 24),
        ],
      ),
    );
  }
}
