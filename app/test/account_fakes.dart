import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart' show DatabaseConnection;
import 'package:drift/native.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shopbandit/auth/durable_auth_store.dart';
import 'package:shopbandit/auth/session.dart';
import 'package:shopbandit/data/db.dart';
import 'package:shopbandit/data/repository.dart';
import 'package:shopbandit/data/sync_service.dart';

import 'fake_remote.dart';

const accountServer = 'https://shop.example.test';
const accountUser = 'user00000000001';
const accountHousehold = 'home00000000001';
const accountEmail = 'member@example.test';

String accountToken({String signature = 'test-signature'}) {
  final payload = base64Url
      .encode(
        utf8.encode(
          jsonEncode({
            'exp':
                DateTime.now()
                    .add(const Duration(days: 1))
                    .millisecondsSinceEpoch ~/
                1000,
            'id': accountUser,
          }),
        ),
      )
      .replaceAll('=', '');
  return 'e30.$payload.$signature';
}

RecordModel accountRecord() => RecordModel.fromJson({
  'id': accountUser,
  'collectionId': '_pb_users_auth_',
  'collectionName': 'users',
  'email': accountEmail,
  'name': 'Member',
  'household': accountHousehold,
  'verified': true,
});

/// A persistent fake shared by fresh AppSession instances. Failure/delay gates
/// exercise the production AuthStore instead of replacing its behavior.
class MemorySecureStorage extends FlutterSecureStorage {
  final values = <String, String>{};
  final operations = <String>[];
  bool failWrite = false;
  bool failDelete = false;
  Completer<void>? writeGate;
  Completer<void>? deleteGate;
  Completer<void>? writeStarted;
  Completer<void>? deleteStarted;

  @override
  Future<String?> read({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async => values[key];

  @override
  Future<void> write({
    required String key,
    required String? value,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    operations.add('write-start');
    if (writeStarted?.isCompleted == false) writeStarted!.complete();
    await writeGate?.future;
    if (failWrite) throw StateError('sensitive-storage-detail');
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
    operations.add('write-end');
  }

  @override
  Future<void> delete({
    required String key,
    AppleOptions? iOptions,
    AndroidOptions? aOptions,
    LinuxOptions? lOptions,
    WebOptions? webOptions,
    AppleOptions? mOptions,
    WindowsOptions? wOptions,
  }) async {
    operations.add('delete-start');
    if (deleteStarted?.isCompleted == false) deleteStarted!.complete();
    await deleteGate?.future;
    if (failDelete) throw StateError('sensitive-storage-detail');
    values.remove(key);
    operations.add('delete-end');
  }
}

class AccountHarness {
  AccountHarness(this.session, this.secure, this.remote);
  final AppSession session;
  final MemorySecureStorage secure;
  final FakeRemote remote;

  Future<void> close() async {
    session.dispose();
    await session.db.close();
  }
}

Future<AccountHarness> createAccountHarness({
  AppDatabase? database,
  MemorySecureStorage? storage,
  Future<http.Response> Function(http.Request request)? request,
}) async {
  SharedPreferences.setMockInitialValues({
    Prefs.serverUrl: accountServer,
    Prefs.notifications: true,
  });
  final secure = storage ?? MemorySecureStorage();
  final db =
      database ??
      AppDatabase(
        DatabaseConnection(
          NativeDatabase.memory(),
          closeStreamsSynchronously: true,
        ),
      );
  final session = AppSession(
    prefs: await SharedPreferences.getInstance(),
    db: db,
    secure: secure,
  );
  await session.init();
  session.pb = PocketBase(
    accountServer,
    authStore: session.pb!.authStore,
    httpClientFactory: () =>
        MockClient(request ?? (_) async => http.Response('{}', 204)),
  );
  session.pb!.authStore.save(accountToken(), accountRecord());
  await (session.pb!.authStore as DurableAuthStore).flush();
  await db.activateIdentity(accountServer, accountUser, accountHousehold);
  final remote = FakeRemote()..online = false;
  session.sync = SyncService(db, remote);
  session.repo = ShopRepository(
    db,
    session.sync!,
    household: accountHousehold,
    userId: accountUser,
  );
  await session.repo!.initializeCategories();
  return AccountHarness(session, secure, remote);
}
