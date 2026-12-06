import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shopbandit/auth/session.dart';
import 'package:shopbandit/data/db.dart';
import 'package:shopbandit/data/repository.dart';
import 'package:shopbandit/data/sync_service.dart';

import 'account_fakes.dart' show MemorySecureStorage;
import 'fake_remote.dart';

const _url = String.fromEnvironment('SHOPBANDIT_TEST_URL');

void main() {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  test(
    'real PocketBase login, offline logout, disk restart and online recovery',
    () async {
      expect([
        'localhost',
        '127.0.0.1',
        'host.docker.internal',
      ], contains(Uri.parse(_url).host));
      final folder = await Directory.systemTemp.createTemp(
        'shopbandit-account-session-',
      );
      final file = File('${folder.path}/local.sqlite');
      final secure = MemorySecureStorage();
      SharedPreferences.setMockInitialValues({Prefs.serverUrl: _url});
      final prefs = await SharedPreferences.getInstance();
      final adminless = PocketBase(_url);
      final email =
          'session${DateTime.now().microsecondsSinceEpoch}@example.test';
      const password = 'SessionIntegration123!';
      await adminless
          .collection('users')
          .create(
            body: {
              'email': email,
              'password': password,
              'passwordConfirm': password,
              'name': 'Session Test',
            },
          );
      await Future<void>.delayed(const Duration(milliseconds: 3100));
      AppSession session = AppSession(
        prefs: prefs,
        db: AppDatabase(NativeDatabase(file)),
        secure: secure,
      );
      try {
        await session.init();
        await expectLater(
          session.login(email, 'IncorrectPassword123!'),
          throwsA(isA<ClientException>()),
        );
        expect(session.loggedIn, isFalse);
        expect(session.pb!.authStore.token, isEmpty);
        expect(prefs.getBool(Prefs.loggedOut), isTrue);
        await Future<void>.delayed(const Duration(milliseconds: 3100));
        await session.login(email, password);
        expect(session.loggedIn, isTrue);
        await session.sync!.sync();
        // Exercise production repository transactions with a disconnected network
        // transport; the server and subsequent recovery remain real PocketBase.
        await session.sync!.dispose();
        session.sync = SyncService(session.db, FakeRemote()..online = false);
        session.repo = ShopRepository(
          session.db,
          session.sync!,
          household: session.household,
          userId: session.userId,
        );
        await session.repo!.addItem('Offline session item', quantity: '3');
        await session.sync!.sync();
        expect(await session.db.pendingCount(), greaterThan(0));
        await session.logout();
        expect(session.loggedIn, isFalse);
        expect(secure.values[authStorageKey], isNull);
        session.dispose();
        await session.db.close();

        session = AppSession(
          prefs: prefs,
          db: AppDatabase(NativeDatabase(file)),
          secure: secure,
        );
        await session.init();
        expect(session.loggedIn, isFalse);
        expect(session.pb!.authStore.token, isEmpty);
        expect(await session.db.select(session.db.listEntries).get(), isEmpty);
        expect(
          await session.db
              .customSelect('SELECT identity FROM session_archives')
              .get(),
          hasLength(1),
        );

        await Future<void>.delayed(const Duration(milliseconds: 3100));
        await session.login(email, password);
        await session.sync!.resetBackoff();
        await session.sync!.sync();
        expect(session.loggedIn, isTrue);
        expect(await session.db.pendingCount(), 0);
        expect(
          (await session.repo!.watchList().first).single.entry.quantity,
          '3',
        );
        expect(
          await session.pb!.collection('list_entries').getFullList(),
          hasLength(1),
        );
        await session
            .logout(); // Online logout also completes with a clean queue.
        expect(session.loggedIn, isFalse);
        expect(
          await session.db
              .customSelect('SELECT identity FROM session_archives')
              .get(),
          isEmpty,
        );
      } finally {
        session.dispose();
        await session.db.close();
        await folder.delete(recursive: true);
      }
    },
    skip: _url.isEmpty
        ? 'Requires an isolated local PocketBase test server'
        : false,
  );
}
