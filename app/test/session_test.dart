import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart' show driftRuntimeOptions;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shopbandit/auth/durable_auth_store.dart';
import 'package:shopbandit/auth/session.dart';
import 'package:shopbandit/data/db.dart';
import 'package:shopbandit/data/remote.dart';
import 'package:shopbandit/data/sync_service.dart';
import 'package:shopbandit/l10n/app_localizations_de.dart';
import 'package:shopbandit/l10n/app_localizations_en.dart';
import 'package:shopbandit/push/push_service.dart';
import 'package:shopbandit/ui/widgets.dart';

import 'account_fakes.dart';
import 'fake_remote.dart';

class DelayedRemote extends FakeRemote {
  final started = Completer<void>();
  final response = Completer<List<Map<String, dynamic>>>();
  @override
  Future<List<Map<String, dynamic>>> listSince(
    String collection,
    String since,
  ) async {
    if (!started.isCompleted) started.complete();
    return response.future;
  }
}

class RejectedRemote extends FakeRemote {
  @override
  Future<void> update(
    String collection,
    String id,
    Map<String, dynamic> body,
  ) async => throw RemoteRejected(403);
}

class DelayedPushRemote extends FakeRemote {
  final started = Completer<void>();
  final response = Completer<void>();
  @override
  Future<void> update(
    String collection,
    String id,
    Map<String, dynamic> body,
  ) async {
    started.complete();
    await response.future;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;

  test('logout clears memory and durable credentials and removes clean active data', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    expect(h.session.loggedIn, isTrue);
    await h.session.logout();
    expect(h.session.loggedIn, isFalse);
    expect(h.session.pb!.authStore.token, isEmpty);
    expect(h.secure.values[authStorageKey], isNull);
    expect(h.session.prefs.getBool(Prefs.loggedOut), isTrue);
    expect(h.session.prefs.getBool(Prefs.notifications), isFalse);
    expect(h.session.repo, isNull);
    expect(await h.session.db.getMeta('user'), isNull);
  });

  test('offline logout preserves pending graph and only exact identity can restore it', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    await h.session.repo!.addItem('Milch', quantity: '2 l');
    await h.session.sync!.sync();
    expect(h.session.sync!.state, SyncState.offline);
    final pending = await h.session.db.pendingCount();
    expect(pending, greaterThan(0));
    await h.session.logout();
    expect(await h.session.db.pendingCount(), 0);
    expect(await h.session.db.select(h.session.db.catalogItems).get(), isEmpty);
    expect(
      await h.session.db.customSelect('SELECT * FROM session_archives').get(),
      hasLength(1),
    );
    for (final identity in [
      (accountServer, 'other-user', accountHousehold),
      ('$accountServer/other-instance', accountUser, accountHousehold),
      (accountServer, accountUser, 'other-household'),
    ]) {
      await h.session.db.activateIdentity(
        identity.$1,
        identity.$2,
        identity.$3,
        restore: true,
      );
      expect(await h.session.db.pendingCount(), 0);
      expect(
        await h.session.db.select(h.session.db.catalogItems).get(),
        isEmpty,
      );
      expect(
        await h.session.db.customSelect('SELECT * FROM session_archives').get(),
        hasLength(1),
      );
    }
    await h.session.db.activateIdentity(
      accountServer,
      accountUser,
      accountHousehold,
      restore: true,
    );
    expect(await h.session.db.pendingCount(), pending);
    expect(
      (await h.session.db.select(h.session.db.catalogItems).getSingle()).name,
      'Milch',
    );
    expect(
      (await h.session.db.select(h.session.db.listEntries).getSingle())
          .quantity,
      '2 l',
    );
    expect(
      await h.session.db.customSelect('SELECT * FROM session_archives').get(),
      isEmpty,
    );
  });

  test('a fresh app process after offline logout cannot authenticate and keeps the archive', () async {
    final directory = await Directory.systemTemp.createTemp(
      'shopbandit-account-restart-',
    );
    addTearDown(() => directory.delete(recursive: true));
    final file = File('${directory.path}/session.sqlite');
    final secure = MemorySecureStorage();
    final h = await createAccountHarness(
      database: AppDatabase(NativeDatabase(file)),
      storage: secure,
    );
    await h.session.repo!.addItem('Apfel');
    await h.session.logout();
    final prefs = h.session.prefs;
    await h.close();
    // Simulate an undeletable old platform credential as well: the persisted
    // logout marker must independently prevent it from being loaded.
    secure.values[authStorageKey] = jsonEncode({
      'server': accountServer,
      'token': accountToken(),
      'model': accountRecord().toJson(),
    });
    final restarted = AppSession(
      prefs: prefs,
      db: AppDatabase(NativeDatabase(file)),
      secure: secure,
    );
    await restarted.init();
    expect(restarted.loggedIn, isFalse);
    expect(restarted.pb!.authStore.token, isEmpty);
    expect(restarted.repo, isNull);
    expect(
      await restarted.db.customSelect('SELECT * FROM session_archives').get(),
      hasLength(1),
    );
    restarted.dispose();
    await restarted.db.close();
  });

  test(
    'PushService failure cannot prevent durable logout or pending preservation',
    () async {
      final h = await createAccountHarness();
      addTearDown(h.close);
      await h.session.repo!.addItem('Brot');
      var cleanupCalls = 0;
      h.session.cleanupNotifications = (_) async {
        cleanupCalls++;
        throw StateError('push unavailable');
      };
      await h.session.logout();
      expect(cleanupCalls, 1);
      expect(h.session.loggedIn, isFalse);
      expect(h.secure.values[authStorageKey], isNull);
      expect(h.session.logoutCleanupWarning, isTrue);
      expect(
        await h.session.db.customSelect('SELECT * FROM session_archives').get(),
        hasLength(1),
      );
    },
  );

  test('real PushService isolates platform failures and retains failed account endpoint cleanup', () async {
    final requests = <http.Request>[];
    final h = await createAccountHarness(
      request: (r) async {
        requests.add(r);
        return http.Response('{}', 503);
      },
    );
    addTearDown(h.close);
    final identity = jsonEncode([accountServer, accountUser]);
    await h.session.prefs.setString(
      Prefs.pushRecords,
      jsonEncode({identity: 'endpoint0000001'}),
    );
    await h.session.prefs.setString(Prefs.pushInstance, 'registration0001');
    PushService.instance.attach(h.session);
    // Workmanager, UnifiedPush and local notifications have no registered
    // platform implementation in this test. Their real failures must be
    // isolated while the real authenticated endpoint deletion is attempted.
    await h.session.logout();
    expect(h.session.loggedIn, isFalse);
    expect(h.session.prefs.getBool(Prefs.loggedOut), isTrue);
    expect(h.session.prefs.getBool(Prefs.notifications), isFalse);
    expect(h.session.prefs.getString(Prefs.pushInstance), isNull);
    expect(h.secure.values[authStorageKey], isNull);
    expect(h.session.logoutCleanupWarning, isTrue);
    expect(requests, hasLength(1));
    expect(requests.single.method, 'DELETE');
    expect(
      requests.single.url.path,
      '/api/collections/push_endpoints/records/endpoint0000001',
    );
    expect(jsonDecode(h.session.prefs.getString(Prefs.pushRecords)!), {
      identity: 'endpoint0000001',
    });
  });

  test('failed secure deletion still prevents restoration through durable logout marker', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    h.secure.failDelete = true;
    await h.session.logout();
    expect(h.secure.values[authStorageKey], isNotNull);
    expect(h.session.logoutCleanupWarning, isTrue);
    final restarted = AppSession(
      prefs: h.session.prefs,
      db: AppDatabase(NativeDatabase.memory()),
      secure: h.secure,
    );
    await restarted.init();
    expect(restarted.loggedIn, isFalse);
    expect(restarted.pb!.authStore.token, isEmpty);
    restarted.dispose();
    await restarted.db.close();
  });

  test('logout does not finish before platform deletion completes', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    h.secure.deleteGate = Completer<void>();
    h.secure.deleteStarted = Completer<void>();
    var completed = false;
    final logout = h.session.logout().then((_) => completed = true);
    await h.secure.deleteStarted!.future;
    expect(completed, isFalse);
    expect(h.session.loggedIn, isFalse);
    h.secure.deleteGate!.complete();
    await logout;
    expect(completed, isTrue);
    expect(h.secure.values[authStorageKey], isNull);
  });

  test('erasure follows an in-flight save and retired stores reject late token refreshes', () async {
    final secure = MemorySecureStorage();
    final store = DurableAuthStore(secure, accountServer);
    secure.writeGate = Completer<void>();
    secure.writeStarted = Completer<void>();
    store.save(accountToken(), accountRecord());
    await secure.writeStarted!.future;
    final erased = store.erase();
    store.save(accountToken(signature: 'late-refresh'), accountRecord());
    secure.writeGate!.complete();
    await erased;
    expect(store.token, isEmpty);
    expect(secure.values, isEmpty);
    expect(secure.operations, [
      'write-start',
      'write-end',
      'delete-start',
      'delete-end',
    ]);
  });

  test('failed writes are reported without exposing storage implementation details', () async {
    final secure = MemorySecureStorage()..failWrite = true;
    final store = DurableAuthStore(secure, accountServer);
    store.save(accountToken(), accountRecord());
    await expectLater(
      store.flush(),
      throwsA(
        isA<StateError>().having((e) => e.message, 'message', 'auth_storage'),
      ),
    );
  });

  test('explicit discard removes only active work and never another account archive', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    await h.session.repo!.addItem('Erhalten');
    await h.session.db.archiveActive(accountServer);
    await h.session.db.activateIdentity(
      accountServer,
      'different-user',
      accountHousehold,
    );
    await h.session.db.setMeta('test', 'active');
    await h.session.db.archiveActive(accountServer, discard: true);
    expect(await h.session.db.getMeta('test'), isNull);
    expect(
      await h.session.db.customSelect('SELECT * FROM session_archives').get(),
      hasLength(1),
    );
    await h.session.db.activateIdentity(
      accountServer,
      accountUser,
      accountHousehold,
      restore: true,
    );
    expect(
      (await h.session.db.select(h.session.db.catalogItems).getSingle()).name,
      'Erhalten',
    );
  });

  test('archive conflict rolls back and preserves both active and archived changes', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    await h.session.repo!.addItem('Milch');
    final before = await h.session.db.pendingCount();
    final key = jsonEncode([accountServer, accountUser, accountHousehold]);
    await h.session.db.customStatement(
      'INSERT INTO session_archives VALUES (?, 1, ?)',
      [key, '{}'],
    );
    await h.session.logout();
    expect(h.session.logoutCleanupWarning, isTrue);
    expect(await h.session.db.pendingCount(), before);
    expect(
      (await h.session.db.select(h.session.db.catalogItems).getSingle()).name,
      'Milch',
    );
    expect(
      await h.session.db.customSelect('SELECT * FROM session_archives').get(),
      hasLength(1),
    );
  });

  test('automatic session expiration preserves pending work', () async {
    final h = await createAccountHarness(
      request: (_) async => http.Response('{}', 401),
    );
    addTearDown(h.close);
    await h.session.repo!.addItem('Butter');
    await h.session.refresh();
    expect(h.session.loggedIn, isFalse);
    expect(h.session.sessionExpired, isTrue);
    expect(
      await h.session.db.customSelect('SELECT * FROM session_archives').get(),
      hasLength(1),
    );
  });

  test(
    'late sync response cannot repopulate the active cache after logout',
    () async {
      final h = await createAccountHarness();
      addTearDown(h.close);
      await h.session.sync!.dispose();
      final remote = DelayedRemote();
      final sync = SyncService(h.session.db, remote);
      h.session.sync = sync;
      final running = sync.sync();
      await remote.started.future;
      await h.session.logout();
      remote.response.complete([
        {
          'id': 'late',
          'household': accountHousehold,
          'key': 'other',
          'name': 'Late category',
          'updated': '2026-01-01 00:00:00.000',
        },
      ]);
      await running;
      expect(await h.session.db.select(h.session.db.categories).get(), isEmpty);
      expect(await h.session.db.select(h.session.db.members).get(), isEmpty);
      expect(await h.session.db.getMeta('user'), isNull);
    },
  );

  test('late successful push acknowledgement cannot remove a stopped session queue entry', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final remote = DelayedPushRemote();
    final sync = SyncService(db, remote);
    await sync.enqueue('list_entries', 'entry', 'update', {'quantity': '2'});
    final running = sync.sync();
    await remote.started.future;
    await sync.dispose();
    remote.response.complete();
    await running;
    expect(await db.pendingCount(), 1);
  });

  test('sync-first logout attempt retains rejected changes without changing ordinary sync behavior', () async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final sync = SyncService(db, RejectedRemote());
    addTearDown(sync.dispose);
    await sync.enqueue('list_entries', 'entry', 'update', {'quantity': '2'});
    await sync.sync(preserveRejected: true);
    expect(sync.state, SyncState.error);
    expect(await db.pendingCount(), 1);
    await sync.resetBackoff();
    await sync.sync();
    expect(await db.pendingCount(), 0);
  });

  test(
    'account password reset uses current email and a shared persisted cooldown',
    () async {
      final calls = <http.Request>[];
      final h = await createAccountHarness(
        request: (r) async {
          calls.add(r);
          return http.Response('', 204);
        },
      );
      addTearDown(h.close);
      await h.session.requestAccountPasswordReset();
      expect(calls, hasLength(1));
      expect(
        calls.single.url.path,
        '/api/collections/users/request-password-reset',
      );
      expect(jsonDecode(calls.single.body), {'email': accountEmail});
      expect(
        h.session.loggedIn,
        isTrue,
      ); // Requesting mail is not changing password.
      expect(h.session.resetAvailable, isFalse);
      await expectLater(
        h.session.requestPasswordReset('arbitrary@example.test'),
        throwsA(isA<StateError>()),
      );
      expect(calls, hasLength(1));
      final restarted = AppSession(
        prefs: h.session.prefs,
        db: AppDatabase(NativeDatabase.memory()),
        secure: h.secure,
      );
      expect(restarted.resetAvailable, isFalse);
      restarted.dispose();
      await restarted.db.close();
    },
  );

  test(
    'reset request cannot overlap and an offline failure is safely translated',
    () async {
      final response = Completer<http.Response>();
      final started = Completer<void>();
      var requests = 0;
      final h = await createAccountHarness(
        request: (_) {
          requests++;
          started.complete();
          return response.future;
        },
      );
      addTearDown(h.close);
      final first = h.session.requestAccountPasswordReset();
      Object? failure;
      final observed = first.then<void>(
        (_) {},
        onError: (Object e) {
          failure = e;
        },
      );
      await expectLater(
        h.session.requestAccountPasswordReset(),
        throwsA(isA<StateError>()),
      );
      await started.future;
      response.completeError(http.ClientException('sensitive-reset-token'));
      await observed;
      expect(requests, 1);
      expect(failure, isNotNull);
      for (final t in [AppLocalizationsDe(), AppLocalizationsEn()]) {
        final message = errorText(t, failure!);
        expect(message, t.errorOffline);
        expect(message, isNot(contains('sensitive-reset-token')));
        expect(message, isNot(contains(accountEmail)));
      }
      expect(h.session.loggedIn, isTrue);
    },
  );

  test('user-facing errors do not echo server tokens, passwords or account existence details', () {
    final secret = 'sensitive-test-token-and-password';
    for (final t in [AppLocalizationsDe(), AppLocalizationsEn()]) {
      expect(errorText(t, StateError(secret)), t.errorGeneric);
      expect(
        errorText(t, RemoteRejected(400, {'token': secret})),
        t.errorGeneric,
      );
      expect(t.resetSent, isNot(contains(secret)));
    }
  });
}
