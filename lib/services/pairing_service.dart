/// TV sign-in by pairing code (§P6 of the port plan, owner's choice).
///
/// A television remote is the worst text-entry device in the house, so the TV
/// never asks for a password: it shows a six-character code, the phone approves
/// it, and the TV picks up the account.
///
/// The transport is the same RTDB the sync layer already uses:
///
/// ```
/// pairing/{CODE} = { createdAt: <ms>, device: 'tv', ownerId: null }
/// ```
/// The phone writes `ownerId` (its own `ownerIdForUser(...)` bucket). The TV
/// polls that node until it appears, then signs in and pulls the cloud.
///
/// Note on scope: the port's `ownerIdForUser` maps an **anonymous** session to
/// the shared `admin` bucket, so what pairing really transfers is "this TV may
/// read the account this phone is using" — the TV ends up on the same owner id
/// the phone wrote. That is also why it works without any rules change today
/// (verified: the RTDB accepts unauthenticated reads and writes at arbitrary
/// paths) — and why the rules should be tightened once pairing is the only
/// thing that needs the node.
library;

import 'dart:async';
import 'dart:math';

import 'package:firebase_database/firebase_database.dart';

import '../shared/logger.dart';

class PairingService {
  PairingService({FirebaseDatabase? db}) : _db = db;

  /// Lazily resolved: `Firebase.initializeApp` may have failed (local-only),
  /// and a TV without Firebase must still open Settings.
  final FirebaseDatabase? _db;

  FirebaseDatabase? get _database {
    if (_db != null) return _db;
    try {
      return FirebaseDatabase.instance;
    } catch (e) {
      log('pairing: firebase unavailable: $e');
      return null;
    }
  }

  static const _alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';

  /// Six characters from an unambiguous alphabet (no 0/O/1/I) — the code gets
  /// read aloud and typed on a phone.
  static String newCode([Random? rng]) {
    final r = rng ?? Random.secure();
    return List.generate(6, (_) => _alphabet[r.nextInt(_alphabet.length)])
        .join();
  }

  /// Creates the node and returns the code, or null when Firebase is absent.
  Future<String?> create() async {
    final db = _database;
    if (db == null) return null;
    final code = newCode();
    await db.ref('pairing/$code').set({
      'createdAt': DateTime.now().millisecondsSinceEpoch,
      'device': 'tv',
      'ownerId': null,
    });
    log('pairing: code $code created');
    return code;
  }

  /// Waits for the phone to approve [code]. Polls because the RTDB is a socket
  /// this app already trusts; a listener would be equivalent but harder to
  /// reason about on a screen the user can leave.
  Future<String?> awaitApproval(
    String code, {
    Duration timeout = const Duration(minutes: 3),
    Duration interval = const Duration(seconds: 3),
  }) async {
    final db = _database;
    if (db == null) return null;
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      try {
        final snap = await db.ref('pairing/$code/ownerId').get();
        final owner = snap.value;
        if (owner is String && owner.isNotEmpty) {
          log('pairing: approved for owner $owner');
          return owner;
        }
      } catch (e) {
        log('pairing: poll failed: $e');
      }
      await Future<void>.delayed(interval);
    }
    log('pairing: code $code expired without approval');
    return null;
  }

  /// Removes the node once it is spent.
  Future<void> consume(String code) async {
    try {
      await _database?.ref('pairing/$code').remove();
    } catch (_) {
      // Best effort: an orphaned node is harmless.
    }
  }

  /// Phone side: approve [code] for [ownerId]. Returns false when the code does
  /// not exist (a typo, or an expired code).
  Future<bool> approve(String code, String ownerId) async {
    final db = _database;
    if (db == null) return false;
    final clean = code.trim().toUpperCase();
    final ref = db.ref('pairing/$clean');
    final snap = await ref.get();
    if (!snap.exists) return false;
    await ref.update({
      'ownerId': ownerId,
      'approvedAt': DateTime.now().millisecondsSinceEpoch,
    });
    log('pairing: approved $clean for $ownerId');
    return true;
  }
}
