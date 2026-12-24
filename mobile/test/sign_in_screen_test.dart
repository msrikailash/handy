import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:handy/data/aus_sync.dart';
import 'package:handy/data/student_login.dart';
import 'package:handy/logic/campus.dart';
import 'package:handy/screens/sign_in_screen.dart';

/// First-time students sign in here, so it must open directly on the form and
/// route the right credential (college password vs. own Handy password).
void main() {
  testWidgets('asks for student ID and password straight away', (tester) async {
    await tester.pumpWidget(
      MaterialApp(home: SignInScreen(signIn: (_) async {})),
    );

    expect(find.text('Sign in and sync'), findsOneWidget);
    expect(find.text('Roll number or admission ID'), findsOneWidget);
    expect(find.text('College portal password'), findsOneWidget);
    expect(find.textContaining('happens on a laptop'), findsNothing);
  });

  testWidgets('sends the detected campus and portal password', (tester) async {
    LoginRequest? seen;
    await tester.pumpWidget(
      MaterialApp(
        home: SignInScreen(
          signIn: (r) async {
            seen = r;
          },
        ),
      ),
    );

    await tester.enterText(find.byType(TextFormField).at(0), '24A91A0501');
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(1), 'portal-pass');
    final button = find.text('Sign in and sync');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(seen, isNotNull);
    expect(seen!.campus, Campus.aec);
    expect(seen!.id, '24A91A0501');
    expect(seen!.portalPassword, 'portal-pass');
    expect(seen!.handyPassword, isNull);
  });

  testWidgets('offers the Handy password after an existing-account error', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SignInScreen(
          signIn: (_) async {
            throw const AusAuthException(
              'handy_password',
              'This Handy account has a password of its own.',
            );
          },
        ),
      ),
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'AUS26-10819');
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(1), 'portal-pass');
    final button = find.text('Sign in and sync');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.text('Existing Handy password'), findsOneWidget);
    expect(find.textContaining('password of its own'), findsOneWidget);
  });

  testWidgets(
    'opens in-app AUS verification when headless Turnstile needs help',
    (tester) async {
      var attempts = 0;
      String? verifiedId;
      String? verifiedPassword;
      await tester.pumpWidget(
        MaterialApp(
          home: SignInScreen(
            signIn: (_) async {
              attempts++;
              if (attempts == 1) {
                throw const AusAuthException(
                  'interaction_required',
                  'Complete the college verification to finish signing in.',
                );
              }
            },
            verifyAus: (id, password) async {
              verifiedId = id;
              verifiedPassword = password;
              return true;
            },
          ),
        ),
      );

      // Any ID containing AUS routes to Aditya University's portal flow.
      await tester.enterText(find.byType(TextFormField).at(0), 'AUS26-10819');
      await tester.pump();
      await tester.enterText(find.byType(TextFormField).at(1), 'portal-pass');
      final button = find.text('Sign in and sync');
      await tester.ensureVisible(button);
      await tester.tap(button);
      await tester.pumpAndSettle();

      expect(verifiedId, 'AUS26-10819');
      expect(verifiedPassword, 'portal-pass');
      expect(attempts, 2);
      expect(find.textContaining('verification'), findsNothing);
    },
  );

  testWidgets('stays on the form when in-app AUS verification is cancelled', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: SignInScreen(
          signIn: (_) async {
            throw const AusAuthException(
              'interaction_required',
              'Complete the college verification to finish signing in.',
            );
          },
          verifyAus: (_, _) async => false,
        ),
      ),
    );

    await tester.enterText(find.byType(TextFormField).at(0), 'AUS26-10819');
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(1), 'portal-pass');
    final button = find.text('Sign in and sync');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(find.textContaining('Verification was cancelled'), findsOneWidget);
  });

  testWidgets('lets a student with their own Handy password sign in', (
    tester,
  ) async {
    LoginRequest? seen;
    await tester.pumpWidget(
      MaterialApp(
        home: SignInScreen(
          signIn: (r) async {
            seen = r;
          },
        ),
      ),
    );

    await tester.tap(find.text('Use an existing Handy password'));
    await tester.pump();
    await tester.enterText(find.byType(TextFormField).at(0), '25B11CS101');
    await tester.enterText(find.byType(TextFormField).at(1), 'my-handy-pass');
    final button = find.text('Sign in');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();

    expect(seen, isNotNull);
    expect(seen!.campus, isNull);
    expect(seen!.handyPassword, 'my-handy-pass');
    expect(seen!.portalPassword, isNull);
  });
}
