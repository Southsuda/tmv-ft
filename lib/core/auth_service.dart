/// Identity — port of `data/remote/AuthManager.kt`.
///
/// Firebase Auth is optional at runtime: if `Firebase.initializeApp()` fails
/// (no network, missing config) the app keeps working as the local `guest`, the
/// same way the Android app falls back before auth resolves.
///
/// **Admin parity with Kotlin.** `AuthManager.kt` special-cases `admin / admin`
/// (and an optional build-time `ADMIN_PASSWORD` define) into
/// `signInAnonymously()`, and `currentUserId` maps an anonymous session to the
/// shared owner id `"admin"`.
/// This port does the same: the shortcut signs in anonymously and the session
/// syncs under the `admin` bucket. That bucket is shared by anyone who uses the
/// admin login, which is exactly Kotlin's behaviour.
library;

import 'dart:async';

import 'package:firebase_auth/firebase_auth.dart';

import '../data/sync/sync_payloads.dart';
import '../shared/logger.dart';

const String _kAdminPassword = String.fromEnvironment('ADMIN_PASSWORD');

class AuthState {
  const AuthState({
    this.uid,
    this.email,
    this.isAnonymous = false,
    this.ready = false,
  });

  /// Signed out.
  static const signedOut = AuthState(ready: true);

  final String? uid;
  final String? email;
  final bool isAnonymous;

  /// False until the first auth event has arrived (Firebase restores sessions
  /// asynchronously, and until then we must not decide "signed out").
  final bool ready;

  bool get isSignedIn => uid != null;

  /// The id local rows are written under. Kotlin parity: an anonymous session
  /// is the shared `admin` bucket, so local rows and cloud writes agree.
  String get ownerId {
    if (uid == null) return 'guest';
    return isAnonymous ? 'admin' : uid!;
  }

  /// Whether a cloud round trip is allowed for this session. Kotlin syncs an
  /// anonymous (admin) session under the shared `admin` owner id.
  bool get canSync => isSignedIn;
}

class AuthService {
  AuthService(this._auth);

  final FirebaseAuth _auth;

  /// Create the service, or null when Firebase is unavailable.
  static AuthService? tryCreate() {
    try {
      final auth = FirebaseAuth.instance;
      log('firebase auth ready (project ${auth.app.options.projectId})');
      return AuthService(auth);
    } catch (e) {
      log('firebase auth unavailable, running local-only: $e');
      return null;
    }
  }

  AuthState get current {
    final u = _auth.currentUser;
    if (u == null) return AuthState.signedOut;
    return AuthState(uid: u.uid, email: u.email, isAnonymous: u.isAnonymous, ready: true);
  }

  Stream<AuthState> authStateChanges() => _auth.authStateChanges().map((u) => u ==
          null
      ? AuthState.signedOut
      : AuthState(uid: u.uid, email: u.email, isAnonymous: u.isAnonymous, ready: true));

  Future<AuthState> signIn(String email, String password) async {
    final e = email.trim();
    // Kotlin `AuthManager.signIn`: the admin login is not a real Firebase
    // account — it signs in anonymously, which maps to the shared `admin`
    // owner bucket.
    if (e == 'admin' &&
        (password == 'admin' ||
            (_kAdminPassword.isNotEmpty && password == _kAdminPassword))) {
      log('auth: admin shortcut -> anonymous session');
      final anon = await _auth.signInAnonymously();
      return _stateOf(anon.user);
    }
    final cred = await _auth.signInWithEmailAndPassword(
        email: e, password: password);
    return _stateOf(cred.user);
  }

  Future<AuthState> signUp(String email, String password) async {
    final cred = await _auth.createUserWithEmailAndPassword(
        email: email.trim(), password: password);
    return _stateOf(cred.user);
  }

  Future<AuthState> signInAnonymously() async {
    final cred = await _auth.signInAnonymously();
    return _stateOf(cred.user);
  }

  Future<void> signOut() => _auth.signOut();

  AuthState _stateOf(User? u) => u == null
      ? AuthState.signedOut
      : AuthState(uid: u.uid, email: u.email, isAnonymous: u.isAnonymous, ready: true);

  /// Kotlin parity for the owner id, exposed for tests/inspection.
  String? get ownerIdFromRule => ownerIdForUser(
      uid: _auth.currentUser?.uid, isAnonymous: _auth.currentUser?.isAnonymous ?? false);
}
