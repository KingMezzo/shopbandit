import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../data/db.dart';
import '../data/remote.dart';
import '../data/repository.dart';
import '../data/sync_service.dart';
import 'durable_auth_store.dart';

export 'durable_auth_store.dart' show authStorageKey;

/// Keys in SharedPreferences.
abstract final class Prefs {
  static const serverUrl = 'server_url';
  static const locale = 'locale';
  static const notifications = 'notifications';
  static const pushRecordId = 'push_record_id';
  static const lastPoll = 'last_poll';
  static const loggedOut = 'logged_out';
  static const resetNotBefore = 'reset_not_before';
  static const pushIdentity = 'push_identity';
  static const pushRecords = 'push_records';
  static const pushInstance = 'push_instance';
  static const sessionEpoch = 'session_epoch';
}

/// Normalizes user input like "shop.example.com/" to "https://shop.example.com".
String normalizeServerUrl(String input) {
  var s = input.trim();
  if (s.isEmpty) return s;
  if (!s.contains('://')) s = 'https://$s';
  while (s.endsWith('/')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

typedef InvitePreview = ({
  String householdName,
  int members,
  bool alreadyMember,
  bool discardsOwn,
});
typedef Invite = ({String id, String token, DateTime expires});

/// Login state, server connection and household actions.
/// Owns the [SyncService]/[ShopRepository] of the logged-in user.
class AppSession extends ChangeNotifier {
  AppSession({
    required this.prefs,
    required this.db,
    FlutterSecureStorage? secure,
  }) : secure = secure ?? const FlutterSecureStorage();

  final SharedPreferences prefs;
  final AppDatabase db;
  final FlutterSecureStorage secure;

  PocketBase? pb;
  SyncService? sync;
  ShopRepository? repo;
  String householdName = '';
  String householdOwner = '';
  Future<void> Function()? _unsubscribe;
  Timer? _syncTimer;
  DurableAuthStore? _store;
  int _generation = 0;
  bool _ending = false;
  bool _authBusy = false;
  bool _disposed = false;
  Future<void>? _logoutFuture;
  Future<void>? _refreshFuture;
  Timer? _resetTimer;
  bool resetBusy = false;
  bool logoutCleanupWarning = false;
  bool logoutPersistenceFailed = false;
  bool sessionExpired = false;

  /// Injected by PushService, so every session-ending path gets local cleanup.
  Future<void> Function(PocketBase client)? cleanupNotifications;

  bool get resetAvailable =>
      !resetBusy &&
      DateTime.now().millisecondsSinceEpoch >=
          (prefs.getInt(Prefs.resetNotBefore) ?? 0);

  @override
  void notifyListeners() {
    if (!_disposed) super.notifyListeners();
  }

  String? get serverUrl => prefs.getString(Prefs.serverUrl);
  RecordModel? get user => pb?.authStore.record;
  bool get loggedIn =>
      !_ending && pb != null && pb!.authStore.isValid && repo != null;
  String get userId => user?.id ?? '';
  String get household => user?.getStringValue('household') ?? '';
  bool get isAdmin => householdOwner.isNotEmpty && householdOwner == userId;

  Future<void> init() async {
    _scheduleResetAvailability();
    final url = serverUrl;
    if (url == null) return;
    await _connect(url);
    if (pb!.authStore.isValid && household.isNotEmpty) {
      try {
        await _startSession();
        unawaited(refresh());
      } catch (_) {
        // A corrupt/conflicting local archive must not prevent the login UI
        // from starting or expose the previous account's active data.
        await logout();
        logoutCleanupWarning = true;
      }
    }
  }

  Future<void> _connect(String url, {bool restore = true}) async {
    String? initial;
    if (restore && prefs.getBool(Prefs.loggedOut) == true) {
      try {
        await secure.delete(key: authStorageKey);
      } catch (_) {
        logoutCleanupWarning = true;
      }
    }
    if (restore && prefs.getBool(Prefs.loggedOut) != true) {
      try {
        initial = await secure.read(key: authStorageKey);
      } catch (_) {
        logoutCleanupWarning = true;
      }
    }
    final store = DurableAuthStore(
      secure,
      normalizeServerUrl(url),
      initial: initial,
    );
    _store = store;
    pb = PocketBase(
      url,
      lang: PlatformDispatcher.instance.locale.languageCode,
      authStore: store,
    );
  }

  /// Checks `/api/health` and stores the server URL.
  Future<bool> setServer(String input) async {
    final url = normalizeServerUrl(input);
    try {
      final res = await http
          .get(Uri.parse('$url/api/health'))
          .timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return false;
    } catch (_) {
      return false;
    }
    if (url != serverUrl) {
      await logout();
      await prefs.setString(Prefs.serverUrl, url);
      await _connect(url);
    }
    notifyListeners();
    return true;
  }

  // ---------------------------------------------------------------- auth --

  Future<void> login(String email, String password) async {
    if (_authBusy || _ending) throw StateError('session_busy');
    _authBusy = true;
    final epoch = ++_generation;
    _store?.retire();
    try {
      await _connect(serverUrl!, restore: false);
      if (epoch != _generation || _ending) return;
      final client = pb!;
      final store = _store!;
      await client
          .collection('users')
          .authWithPassword(email.trim(), password)
          .timeout(const Duration(seconds: 20));
      if (epoch != _generation || _ending) return;
      await store.flush();
      if (epoch != _generation || _ending) return;
      if (!await prefs.setInt(
        Prefs.sessionEpoch,
        DateTime.now().microsecondsSinceEpoch,
      )) {
        throw StateError('auth_storage');
      }
      if (!await prefs.setBool(Prefs.loggedOut, false)) {
        throw StateError('auth_storage');
      }
      if (epoch != _generation || _ending) return;
      sessionExpired = false;
      logoutCleanupWarning = false;
      await _startSession(restoreArchive: true);
    } catch (_) {
      // In particular, retire a timed-out auth request: its eventual SDK save
      // must not establish a persisted session after the UI reported failure.
      await logout();
      rethrow;
    } finally {
      _authBusy = false;
    }
  }

  Future<void> register(String name, String email, String password) async {
    await pb!
        .collection('users')
        .create(
          body: {
            'name': name.trim(),
            'email': email.trim(),
            'password': password,
            'passwordConfirm': password,
          },
        );
    unawaited(
      pb!
          .collection('users')
          .requestVerification(email.trim())
          .catchError((_) {}),
    );
    await login(email, password);
  }

  Future<void> requestPasswordReset(String email) async {
    if (!resetAvailable) throw StateError('reset_cooldown');
    resetBusy = true;
    notifyListeners();
    try {
      if (!await prefs.setInt(
        Prefs.resetNotBefore,
        DateTime.now().add(const Duration(minutes: 2)).millisecondsSinceEpoch,
      )) {
        throw StateError('auth_storage');
      }
      _scheduleResetAvailability();
      await pb!
          .collection('users')
          .requestPasswordReset(email.trim())
          .timeout(const Duration(seconds: 20));
    } finally {
      resetBusy = false;
      notifyListeners();
    }
  }

  Future<void> requestAccountPasswordReset() {
    final email = user?.getStringValue('email') ?? '';
    if (!loggedIn || email.isEmpty) throw StateError('session_ended');
    return requestPasswordReset(email);
  }

  void _scheduleResetAvailability() {
    _resetTimer?.cancel();
    final remaining =
        (prefs.getInt(Prefs.resetNotBefore) ?? 0) -
        DateTime.now().millisecondsSinceEpoch;
    if (remaining > 0) {
      _resetTimer = Timer(Duration(milliseconds: remaining), notifyListeners);
    }
  }

  Future<void> resendVerification() => pb!
      .collection('users')
      .requestVerification(user!.getStringValue('email'));

  Future<void> logout({bool discardPending = false, bool expired = false}) {
    return _logoutFuture ??= _logout(
      discardPending: discardPending,
      expired: expired,
    ).whenComplete(() => _logoutFuture = null);
  }

  Future<void> _logout({
    required bool discardPending,
    required bool expired,
  }) async {
    _ending = true;
    ++_generation;
    sessionExpired = expired;
    logoutCleanupWarning = false;
    final client = pb;
    final cleanupClient = client == null
        ? null
        : PocketBase(
            client.baseURL,
            httpClientFactory: client.httpClientFactory,
            authStore: AuthStore()
              ..save(client.authStore.token, client.authStore.record),
          );
    final store = _store;
    store?.retire(); // Fence synchronous SDK saves BEFORE any await.
    client?.authStore.clear();
    final stop = _stopSession();
    notifyListeners(); // Router leaves protected routes immediately.
    var durable = false;
    try {
      durable = await prefs.setBool(Prefs.loggedOut, true);
    } catch (_) {
      /* secure deletion below is the second durability barrier */
    }
    try {
      if (store != null) {
        await store.erase();
      } else {
        await secure.delete(key: authStorageKey);
      }
      durable = true;
    } catch (_) {
      logoutCleanupWarning = true;
    }
    try {
      if (!await prefs.setBool(Prefs.notifications, false)) {
        logoutCleanupWarning = true;
      }
    } catch (_) {
      logoutCleanupWarning = true;
    }
    await stop;
    try {
      await db.archiveActive(serverUrl ?? '', discard: discardPending);
    } catch (_) {
      // The transaction rolls back and preserves the active data for recovery.
      logoutCleanupWarning = true;
    }
    if (cleanupClient != null && cleanupNotifications != null) {
      try {
        await cleanupNotifications!(cleanupClient)
            .timeout(const Duration(seconds: 3));
      } catch (_) {
        logoutCleanupWarning = true;
      }
      cleanupClient.authStore.clear();
    }
    _ending = false;
    logoutPersistenceFailed = !durable;
    notifyListeners();
    if (!durable) throw StateError('logout_persistence');
  }

  Future<void> updateName(String name) async {
    await pb!.collection('users').update(userId, body: {'name': name.trim()});
    await refresh();
  }

  // ------------------------------------------------------------- session --

  Future<void> _startSession({bool restoreArchive = false}) async {
    final epoch = ++_generation;
    final client = pb!;
    final h = household;
    final owner = userId;
    await _stopSession();
    if (epoch != _generation || _ending) return;
    await db.activateIdentity(
      normalizeServerUrl(serverUrl!),
      owner,
      h,
      restore: restoreArchive,
    );
    if (epoch != _generation || _ending) return;
    final remote = PocketBaseRemote(client);
    sync = SyncService(db, remote);
    repo = ShopRepository(db, sync!, household: h, userId: userId);
    await repo!.initializeCategories();
    if (epoch != _generation || _ending) return;
    notifyListeners();

    unawaited(_loadHousehold());
    unawaited(sync!.sync());
    unawaited(_subscribe(remote, epoch, sync!));
    _syncTimer = Timer.periodic(
      const Duration(minutes: 2),
      (_) => sync?.sync(),
    );
  }

  Future<void> _subscribe(
    PocketBaseRemote remote,
    int epoch,
    SyncService target,
  ) async {
    try {
      final unsubData = await remote.subscribe((e) {
        if (epoch == _generation && !_ending) unawaited(target.applyEvent(e));
      });
      if (epoch != _generation || _ending) {
        await unsubData();
        return;
      }
      // reconnects of the realtime connection → catch up on missed changes
      final unsubConnect = await remote.pb.realtime.subscribe('PB_CONNECT', (
        _,
      ) {
        if (epoch == _generation && !_ending) unawaited(target.sync());
      });
      if (epoch != _generation || _ending) {
        await unsubData();
        await unsubConnect();
        return;
      }
      _unsubscribe = () async {
        await unsubData();
        await unsubConnect();
      };
    } catch (_) {
      // offline: the periodic sync and the next resume take over
    }
  }

  Future<void> _stopSession() async {
    _syncTimer?.cancel();
    _syncTimer = null;
    final u = _unsubscribe;
    _unsubscribe = null;
    final oldSync = sync;
    sync = null;
    repo = null;
    householdName = '';
    householdOwner = '';
    if (oldSync != null) unawaited(oldSync.dispose());
    if (u != null) {
      await u().timeout(const Duration(seconds: 2)).catchError((_) {});
    }
  }

  Future<void> _loadHousehold() async {
    final client = pb;
    final epoch = _generation;
    final home = household;
    try {
      final h = await client!
          .collection('households')
          .getOne(home)
          .timeout(const Duration(seconds: 20));
      if (epoch != _generation || _ending) return;
      householdName = h.getStringValue('name');
      householdOwner = h.getStringValue('owner');
      notifyListeners();
    } catch (_) {}
  }

  /// Refreshes the auth record (household may have changed on the server)
  /// and syncs. Called on app start and resume.
  Future<void> refresh() =>
      _refreshFuture ??= _refresh().whenComplete(() => _refreshFuture = null);

  Future<void> _refresh() async {
    final client = pb;
    final epoch = _generation;
    if (_ending || client == null) return;
    if (!client.authStore.isValid) {
      if (repo != null) await logout(expired: true);
      return;
    }
    final before = household;
    try {
      await client
          .collection('users')
          .authRefresh()
          .timeout(const Duration(seconds: 20));
    } on ClientException catch (e) {
      if (e.statusCode == 401 || e.statusCode == 403 || e.statusCode == 404) {
        if (epoch == _generation && !_ending) await logout(expired: true);
      }
      return;
    } on TimeoutException {
      return;
    }
    if (epoch != _generation || _ending) return;
    try {
      await _store?.flush();
    } catch (_) {
      if (epoch == _generation && !_ending) await logout();
      return;
    }
    if (epoch != _generation || _ending || client != pb) return;
    if (household != before || repo == null) {
      await _startSession();
    } else {
      await sync?.resetBackoff();
      unawaited(sync?.sync());
      unawaited(_loadHousehold());
      notifyListeners();
    }
  }

  // ----------------------------------------------------------- household --

  Future<Map<String, dynamic>> _post(
    String path, [
    Map<String, dynamic> body = const {},
  ]) async {
    final res = await pb!.send<dynamic>(path, method: 'POST', body: body);
    return (res as Map).cast<String, dynamic>();
  }

  Future<Invite> createInvite() async {
    final r = await _post('/api/shopbandit/invites/create');
    return (
      id: r['id'] as String,
      token: r['token'] as String,
      expires: DateTime.parse(r['expires'] as String),
    );
  }

  Future<void> revokeInvite(String id) =>
      _post('/api/shopbandit/invites/revoke', {'id': id});

  Future<InvitePreview> checkInvite(String token) async {
    final r = await _post('/api/shopbandit/invites/check', {'token': token});
    return (
      householdName: r['household_name'] as String,
      members: (r['members'] as num).toInt(),
      alreadyMember: r['already_member'] == true,
      discardsOwn: r['discards_own'] == true,
    );
  }

  Future<void> acceptInvite(String token) async {
    await sync?.sync(); // push pending changes of the old household first
    await _post('/api/shopbandit/invites/accept', {'token': token});
    await refresh();
  }

  Future<void> leaveHousehold() async {
    await sync?.sync();
    await _post('/api/shopbandit/household/leave');
    await refresh();
  }

  Future<void> removeMember(String memberId) async {
    await _post('/api/shopbandit/household/remove', {'user': memberId});
    await sync?.sync();
  }

  Future<void> renameHousehold(String name) async {
    await pb!
        .collection('households')
        .update(household, body: {'name': name.trim()});
    await _loadHousehold();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_generation;
    _store?.retire();
    _resetTimer?.cancel();
    unawaited(_stopSession());
    super.dispose();
  }
}
