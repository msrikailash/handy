import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'shared_workspace.dart';

final handySync = HandySync();

/// A second Firebase app keeps the college session separate from the
/// student's password-protected HandySync account.
class HandySync {
  HandySync({String? Function()? currentOwner})
    : _currentOwner =
          currentOwner ?? (() => FirebaseAuth.instance.currentUser?.uid);
  final String? Function() _currentOwner;
  static const _key = 'handysync.owner.v1';
  static const _storage = FlutterSecureStorage();
  Future<FirebaseApp>? _app;
  FirebaseAuth? _auth;
  FirebaseFirestore? _db;
  String? _owner;
  String? _roll;

  Future<void> _init() async {
    final app = await (_app ??= Firebase.initializeApp(
      name: 'HandySync',
      options: const FirebaseOptions(
        projectId: 'handysync-app',
        messagingSenderId: '802907092943',
        appId: '1:802907092943:android:ac61e9d76a5fa1c1f884ba',
        apiKey: 'AIzaSyDnUbOqYLxZAm7t1tjtHSUIKq2abTfcDTg',
      ),
    ));
    _auth ??= FirebaseAuth.instanceFor(app: app);
    _db ??= FirebaseFirestore.instanceFor(app: app);
  }

  bool linked(String? owner) =>
      owner != null &&
      _owner == owner &&
      _currentOwner() == owner &&
      _roll != null &&
      _auth?.currentUser?.email?.toUpperCase() == '$_roll@HANDYSYNC.APP';

  Future<bool> restore(String owner, String roll) async {
    if (linked(owner)) return _roll == roll;
    if (await _storage.read(key: _key) != owner) return false;
    await _init();
    if (_auth!.currentUser?.email?.toUpperCase() != '$roll@HANDYSYNC.APP' ||
        _currentOwner() != owner) {
      return false;
    }
    _owner = owner;
    _roll = roll;
    return true;
  }

  Future<void> connect(String owner, String roll, String password) async {
    await _init();
    final email = '${roll.toLowerCase()}@handysync.app';
    final result = await _auth!.signInWithEmailAndPassword(
      email: email,
      password: password,
    );
    if (result.user?.email?.toLowerCase() != email ||
        _currentOwner() != owner) {
      await _auth!.signOut();
      throw StateError('Account changed');
    }
    await _storage.write(key: _key, value: owner);
    _owner = owner;
    _roll = roll;
  }

  Future<void> disconnect() async {
    _owner = null;
    _roll = null;
    try {
      if (_auth == null && await _storage.read(key: _key) != null) {
        await _init();
      }
      await _auth?.signOut();
    } finally {
      await _storage.delete(key: _key);
    }
  }

  DocumentReference<Row> _doc(String owner) {
    if (!linked(owner)) throw StateError('Account changed');
    return _db!.collection('workspaces').doc(_auth!.currentUser!.uid);
  }

  Stream<SharedWorkspace> watch(String owner) {
    final ref = _doc(owner);
    final roll = _roll!;
    return ref
        .snapshots(includeMetadataChanges: true)
        .where((s) => linked(owner) && s.exists && !s.metadata.hasPendingWrites)
        .map((s) => SharedWorkspace(ref.id, roll, s.data()!['data'] as String));
  }

  Future<SharedWorkspace> change(
    String owner,
    void Function(SharedWorkspace) edit,
  ) async {
    final ref = _doc(owner);
    final roll = _roll!;
    return _db!.runTransaction((tx) async {
      final snap = await tx.get(ref);
      final old = snap.data()?['data'] as String?;
      final workspace = SharedWorkspace(ref.id, roll, old);
      edit(workspace);
      final data = workspace.encode();
      if (!linked(owner) || ref.id != _auth!.currentUser?.uid) {
        throw StateError('Account changed');
      }
      if (data != old) tx.set(ref, {'data': data}, SetOptions(merge: true));
      return workspace;
    }, timeout: const Duration(seconds: 20));
  }
}
