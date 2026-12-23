import 'package:firebase_auth/firebase_auth.dart';

import '../logic/campus.dart';
import 'aus_sync.dart';
import 'portal_auth.dart';
import 'repository.dart';

/// The two passwords have different destinations. A Handy-only login can
/// open an existing account, but can never create a new one.
class LoginRequest {
  const LoginRequest.college({
    required this.id,
    required Campus college,
    required String password,
    this.handyPassword,
  }) : campus = college,
       portalPassword = password;

  const LoginRequest.existing({required this.id, required String password})
    : campus = null,
      portalPassword = null,
      handyPassword = password;

  final String id;
  final Campus? campus;
  final String? portalPassword;
  final String? handyPassword;
}

class StudentLogin {
  StudentLogin(this._repository, this._aus, this._other);

  final Repository _repository;
  final AusSync _aus;
  final PortalAuth _other;

  Future<void> signIn(LoginRequest request) async {
    final roll = request.id.trim().toUpperCase();
    final campus = request.campus;
    final password = request.portalPassword;
    if (roll.isEmpty || (password ?? request.handyPassword ?? '').isEmpty) {
      throw const PortalAuthException(
        'missing_credentials',
        'Enter your student ID and password.',
      );
    }
    try {
      if (campus == null) {
        await _repository.signIn(roll, request.handyPassword!);
        if (!await _repository.hasStudentProfile()) {
          throw const PortalAuthException(
            'incomplete',
            'Sign in with Campus Connect to finish setting up your profile.',
          );
        }
      } else if (campus.usesWebViewLogin) {
        await _aus.signInAndSync(
          rollNumber: roll,
          password: password!,
          handyPassword: request.handyPassword,
        );
      } else {
        await _other.signIn(
          rollNumber: roll,
          password: password!,
          campus: campus,
        );
      }
    } catch (_) {
      // Auth emits as soon as Firebase accepts a credential, before the
      // student stub and import batch have necessarily been written.
      if (_repository.currentUid != null) await _repository.signOut();
      rethrow;
    }
  }
}

String loginError(Object error) {
  if (error is AusAuthException) return error.message;
  if (error is PortalAuthException) return error.message;
  if (error is FirebaseAuthException) {
    return switch (error.code) {
      'invalid-credential' ||
      'invalid-login-credentials' ||
      'user-not-found' ||
      'wrong-password' =>
        'Check your Handy password or sign in with Campus Connect.',
      'too-many-requests' =>
        'Too many sign-in attempts. Please wait a few minutes.',
      'user-disabled' => 'This Handy account is disabled. Contact support.',
      _ => 'Could not sign in to Handy. Check your connection and try again.',
    };
  }
  if (error is FirebaseException && error.code == 'permission-denied') {
    return 'Handy could not save your college profile. Please contact support.';
  }
  return 'Could not finish syncing your profile. Check your connection and try again.';
}
