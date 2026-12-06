import 'dart:async';
import 'dart:convert';

import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pocketbase/pocketbase.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:unifiedpush_platform_interface/unifiedpush_platform_interface.dart';
import 'package:workmanager/workmanager.dart';

import '../auth/session.dart';
import '../core/items.dart' show newRecordId;
import 'notifications.dart';

const _pollTask = 'shopbandit-poll';
const _instance = 'default';

// Talks to unifiedpush_android directly: the `unifiedpush` wrapper package
// also pulls in the Linux implementation with a native BoringSSL build.
UnifiedPushPlatform get _up => UnifiedPushPlatform.instance;

enum PushMode { off, unifiedPush, polling }

/// Must run before runApp: the UnifiedPush receiver may start the app in the
/// background just to deliver a message.
Future<void> initPushCallbacks({required void Function() onListChanged}) async {
  await _up.initializeCallback(
    onNewEndpoint: (endpoint, instance) => PushService.instance
        ._onNewEndpoint(endpoint.url, instance)
        .catchError((_) {}),
    onRegistrationFailed: (_, _) {},
    onUnregistered: (instance) =>
        PushService.instance._onUnregistered(instance).catchError((_) {}),
    onMessage: (message, instance) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.reload();
      if (prefs.getBool(Prefs.loggedOut) == true ||
          prefs.getBool(Prefs.notifications) != true) {
        return;
      }
      if (instance != (prefs.getString(Prefs.pushInstance) ?? _instance)) {
        return;
      }
      final epoch = prefs.getInt(Prefs.sessionEpoch) ?? 0;
      // Messages are not authenticated to a household. Only dispatch while the
      // attached session is current; logout/background workers use disk gates.
      final attached = PushService.instance._session;
      if (attached?.pb != null && attached?.loggedIn != true) return;
      if (attached?.pb == null) {
        try {
          final data = jsonDecode(
            await const FlutterSecureStorage().read(key: authStorageKey) ?? '',
          ) as Map<String, dynamic>;
          if (data['server'] != null &&
              data['server'] !=
                  normalizeServerUrl(prefs.getString(Prefs.serverUrl) ?? '')) {
            return;
          }
          final auth = AuthStore()
            ..save(
              data['token'] as String,
              RecordModel.fromJson(data['model'] as Map<String, dynamic>),
            );
          if (!auth.isValid) return;
        } catch (_) {
          return;
        }
      }
      final data = _decode(message.content);
      if (data['type'] != 'items_added') return;
      onListChanged();
      // app open: the list updates live, no notification needed
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
        return;
      }
      await showItemsAdded(
        prefs,
        (data['by'] as List? ?? const []).map((e) => e.toString()).toList(),
        (data['count'] as num?)?.toInt() ?? 0,
        sessionEpoch: epoch,
      );
    },
  );
  await Workmanager().initialize(pollCallbackDispatcher);
}

Map<String, dynamic> _decode(List<int> bytes) {
  try {
    return (jsonDecode(utf8.decode(bytes)) as Map).cast<String, dynamic>();
  } catch (_) {
    return const {};
  }
}

/// Registers the device for notifications: UnifiedPush when a distributor
/// app (e.g. ntfy) is installed, otherwise periodic polling via WorkManager.
class PushService {
  PushService._();
  static final instance = PushService._();

  AppSession? _session;
  int _operation = 0;
  Future<void> _endpointTail = Future.value();

  Future<void> _serializeEndpoint(Future<void> Function() action) {
    final next = _endpointTail.then((_) => action());
    _endpointTail = next.catchError((_) {});
    return next;
  }

  void attach(AppSession session) {
    ++_operation;
    _session = session;
    session.cleanupNotifications = (client) => disable(client: client);
  }

  Future<List<String>> distributors() => _up.getDistributors(const []);

  Future<PushMode> currentMode() async {
    final prefs = _session?.prefs;
    if (prefs == null) return PushMode.off;
    if (prefs.getBool(Prefs.notifications) != true) return PushMode.off;
    return await _up.getDistributor() != null
        ? PushMode.unifiedPush
        : PushMode.polling;
  }

  /// Turns notifications on. [distributor] picks one of [distributors()].
  Future<PushMode> enable({String? distributor}) async {
    if (_session?.loggedIn != true) return PushMode.off;
    final session = _session!;
    final operation = ++_operation;
    final prefs = session.prefs;
    final epoch = prefs.getInt(Prefs.sessionEpoch) ?? 0;
    bool current() =>
        _operation == operation &&
        _session == session &&
        session.loggedIn &&
        (prefs.getInt(Prefs.sessionEpoch) ?? 0) == epoch &&
        prefs.getBool(Prefs.loggedOut) != true;
    await requestNotificationPermission();
    if (!current()) return PushMode.off;
    await prefs.setBool(Prefs.notifications, true);
    if (!current()) return PushMode.off;
    if (distributor != null) await _up.saveDistributor(distributor);
    if (!current()) return PushMode.off;
    final hasDistributor =
        distributor != null || await _up.tryUseCurrentOrDefaultDistributor();
    if (!current() || prefs.getBool(Prefs.notifications) != true) {
      return PushMode.off;
    }
    if (hasDistributor) {
      final instance = newRecordId();
      await prefs.setString(Prefs.pushInstance, instance);
      if (!current() || prefs.getString(Prefs.pushInstance) != instance) {
        return PushMode.off;
      }
      await Workmanager().cancelByUniqueName(_pollTask);
      if (!current() ||
          prefs.getString(Prefs.pushInstance) != instance ||
          prefs.getBool(Prefs.notifications) != true) {
        return PushMode.off;
      }
      await _up.register(instance, const [], null, null);
      if (!current()) return PushMode.off;
      return PushMode.unifiedPush;
    }
    await prefs.setString(
      Prefs.lastPoll,
      DateTime.now().toUtc().toIso8601String(),
    );
    if (!current()) return PushMode.off;
    await Workmanager().registerPeriodicTask(
      _pollTask,
      _pollTask,
      frequency: const Duration(minutes: 15),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
    return current() ? PushMode.polling : PushMode.off;
  }

  Future<void> disable({PocketBase? client}) async {
    final operation = ++_operation;
    final instance = _session?.prefs.getString(Prefs.pushInstance) ?? _instance;
    var failed = false;
    Future<void> attempt(Future<void> Function() action) async {
      try {
        await action().timeout(const Duration(seconds: 2));
      } catch (_) {
        failed = true;
      }
    }

    await attempt(() async {
      await _session?.prefs.setBool(Prefs.notifications, false);
      if (_operation == operation) {
        await _session?.prefs.remove(Prefs.pushInstance);
      }
    });
    await Future.wait([
      attempt(() async {
        if (_operation == operation) {
          await Workmanager().cancelByUniqueName(_pollTask);
        }
      }),
      attempt(() async {
        if (await _up.getDistributor() != null) await _up.unregister(instance);
      }),
      attempt(() async {
        if (_operation == operation) await cancelItemNotifications();
      }),
      attempt(() async {
        if (_operation == operation) {
          await _deleteEndpointRecord(client: client);
        }
      }),
    ]);
    if (failed) throw StateError('push_cleanup');
  }

  /// Re-register on every app start (UnifiedPush requirement).
  Future<void> resume() async {
    final session = _session;
    final operation = _operation;
    final epoch = session?.prefs.getInt(Prefs.sessionEpoch) ?? 0;
    final instance = session?.prefs.getString(Prefs.pushInstance) ?? _instance;
    if (_session?.loggedIn != true ||
        _session?.prefs.getBool(Prefs.notifications) != true) {
      return;
    }
    if (await _up.getDistributor() != null) {
      if (_operation != operation ||
          _session != session ||
          session?.loggedIn != true ||
          session?.prefs.getBool(Prefs.notifications) != true ||
          (session?.prefs.getInt(Prefs.sessionEpoch) ?? 0) != epoch ||
          (session?.prefs.getString(Prefs.pushInstance) ?? _instance) !=
              instance) {
        return;
      }
      await _up.register(instance, const [], null, null);
    }
  }

  Future<void> _onNewEndpoint(
    String url,
    String instance,
  ) => _serializeEndpoint(() async {
    final s = _session;
    if (s == null ||
        s.pb == null ||
        !s.loggedIn ||
        s.prefs.getBool(Prefs.notifications) != true) {
      return;
    }
    if (instance != (s.prefs.getString(Prefs.pushInstance) ?? _instance)) {
      return;
    }
    final client = s.pb!;
    final user = s.userId;
    final operation = _operation;
    final epoch = s.prefs.getInt(Prefs.sessionEpoch) ?? 0;
    await _deleteEndpointRecordNow();
    if (_operation != operation ||
        (s.prefs.getInt(Prefs.sessionEpoch) ?? 0) != epoch ||
        instance != (s.prefs.getString(Prefs.pushInstance) ?? _instance) ||
        !s.loggedIn ||
        s.pb != client ||
        s.prefs.getBool(Prefs.notifications) != true) {
      return;
    }
    try {
      final r = await client
          .collection('push_endpoints')
          .create(body: {'user': user, 'endpoint_url': url});
      // Keep the cleanup reference even when this response races with logout.
      final records = _endpointRecords(s, client);
      records[jsonEncode([client.baseURL, user])] = r.id;
      await s.prefs.setString(Prefs.pushRecords, jsonEncode(records));
      if (_operation != operation ||
          (s.prefs.getInt(Prefs.sessionEpoch) ?? 0) != epoch ||
          instance != (s.prefs.getString(Prefs.pushInstance) ?? _instance) ||
          !s.loggedIn ||
          s.pb != client ||
          s.prefs.getBool(Prefs.notifications) != true) {
        await _deleteEndpointRecordNow(client: client);
      }
    } catch (_) {
      /* Never log server responses or endpoint capability URLs. */
    }
  });

  Future<void> _onUnregistered(String instance) async {
    if (instance ==
        (_session?.prefs.getString(Prefs.pushInstance) ?? _instance)) {
      await _deleteEndpointRecord();
    }
  }

  Map<String, String> _endpointRecords(AppSession s, PocketBase target) {
    final raw = s.prefs.getString(Prefs.pushRecords);
    final records = raw == null
        ? <String, String>{}
        : (jsonDecode(raw) as Map).cast<String, String>();
    final legacy = s.prefs.getString(Prefs.pushRecordId);
    if (legacy != null) {
      records.putIfAbsent(
        s.prefs.getString(Prefs.pushIdentity) ??
            jsonEncode([target.baseURL, target.authStore.record?.id]),
        () => legacy,
      );
    }
    return records;
  }

  Future<void> _deleteEndpointRecord({PocketBase? client}) =>
      _serializeEndpoint(() => _deleteEndpointRecordNow(client: client));

  Future<void> _deleteEndpointRecordNow({PocketBase? client}) async {
    final s = _session;
    if (s == null) return;
    final target = client ?? s.pb;
    if (target == null || !target.authStore.isValid) return;
    final identity = jsonEncode([target.baseURL, target.authStore.record?.id]);
    final records = _endpointRecords(s, target);
    final id = records[identity];
    if (id == null) return;
    try {
      await target
          .collection('push_endpoints')
          .delete(id)
          .timeout(const Duration(seconds: 2));
    } on ClientException catch (e) {
      if (e.statusCode != 404) rethrow;
    }
    records.remove(identity);
    await s.prefs.setString(Prefs.pushRecords, jsonEncode(records));
    if (s.prefs.getString(Prefs.pushRecordId) == id) {
      await s.prefs.remove(Prefs.pushRecordId);
      await s.prefs.remove(Prefs.pushIdentity);
    }
  }
}

/// WorkManager fallback without a UnifiedPush distributor: checks every
/// ~15 minutes for entries other members added since the last check.
@pragma('vm:entry-point')
void pollCallbackDispatcher() {
  Workmanager().executeTask((task, _) async {
    WidgetsFlutterBinding.ensureInitialized();
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final url = prefs.getString(Prefs.serverUrl);
    final epoch = prefs.getInt(Prefs.sessionEpoch) ?? 0;
    if (url == null ||
        prefs.getBool(Prefs.notifications) != true ||
        prefs.getBool(Prefs.loggedOut) == true) {
      return true;
    }
    const secure = FlutterSecureStorage();
    final pb = PocketBase(
      url,
      // The worker is read-only: loading credentials must never write an old
      // auth snapshot back over a foreground logout.
      authStore: AuthStore(),
    );
    try {
      final data = jsonDecode(
        await secure.read(key: authStorageKey) ?? '',
      ) as Map<String, dynamic>;
      if (data['server'] != null && data['server'] != normalizeServerUrl(url)) {
        return true;
      }
      pb.authStore.save(
        data['token'] as String,
        RecordModel.fromJson(data['model'] as Map<String, dynamic>),
      );
    } catch (_) {
      return true;
    }
    if (!pb.authStore.isValid) return true;
    final me = pb.authStore.record!.id;
    final since =
        prefs.getString(Prefs.lastPoll) ??
        DateTime.now().toUtc().toIso8601String();
    final now = DateTime.now().toUtc().toIso8601String();
    try {
      final entries = await pb
          .collection('list_entries')
          .getFullList(
            fields: 'added_by',
            filter: pb.filter(
              'created > {:since} && added_by != {:me} && deleted = false && checked = false',
              {'since': since.replaceFirst('T', ' '), 'me': me},
            ),
          );
      await prefs.reload();
      if (prefs.getBool(Prefs.loggedOut) == true ||
          prefs.getBool(Prefs.notifications) != true ||
          prefs.getString(Prefs.serverUrl) != url ||
          (prefs.getInt(Prefs.sessionEpoch) ?? 0) != epoch) {
        return true;
      }
      await prefs.setString(Prefs.lastPoll, now);
      if (entries.isEmpty) return true;
      final users = await pb.collection('users').getFullList(fields: 'id,name');
      final names = {for (final u in users) u.id: u.getStringValue('name')};
      final by = entries
          .map((e) => names[e.getStringValue('added_by')] ?? '')
          .where((n) => n.isNotEmpty)
          .toSet()
          .toList();
      await showItemsAdded(prefs, by, entries.length, sessionEpoch: epoch);
    } catch (_) {
      // offline or token expired: try again next round
    }
    return true;
  });
}
