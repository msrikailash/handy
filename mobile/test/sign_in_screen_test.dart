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
  });

  testWidgets('shows an error when the portal requires interaction', (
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

    expect(find.textContaining('Complete the college verification'), findsOneWidget);
  });

  testWidgets('shows an error when verification fails', (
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

    expect(find.textContaining('Complete the college verification'), findsOneWidget);
  });
}
