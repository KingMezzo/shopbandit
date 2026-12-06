import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:shopbandit/auth/session.dart';
import 'package:shopbandit/push/push_service.dart';
import 'package:unifiedpush_platform_interface/data/failed_reason.dart';
import 'package:unifiedpush_platform_interface/data/push_endpoint.dart';
import 'package:unifiedpush_platform_interface/data/push_message.dart';
import 'package:unifiedpush_platform_interface/unifiedpush_platform_interface.dart';
import 'package:workmanager/workmanager.dart';

import 'account_fakes.dart';

/// Real PushService orchestration with controllable existing plugin boundaries.
/// The service's private generation/instance checks remain production code.
class ControlledUnifiedPush extends DefaultUnifiedPush {
  void Function(PushEndpoint, String)? newEndpoint;
  final registered = <String>[];
  final unregistered = <String>[];
  Completer<bool>? availability;
  Completer<void>? availabilityStarted;
  Completer<String?>? nextDistributor;
  Completer<void>? distributorStarted;

  @override
  Future<void> initializeCallback({
    void Function(PushEndpoint endpoint, String instance)? onNewEndpoint,
    void Function(FailedReason reason, String instance)? onRegistrationFailed,
    void Function(String instance)? onUnregistered,
    void Function(PushMessage message, String instance)? onMessage,
  }) async {
    newEndpoint = onNewEndpoint;
  }

  @override
  Future<String?> getDistributor() async {
    final pending = nextDistributor;
    nextDistributor = null;
    if (pending != null) {
      distributorStarted?.complete();
      return pending.future;
    }
    return 'test.distributor';
  }

  @override
  Future<bool> tryUseCurrentOrDefaultDistributor() async {
    final pending = availability;
    availability = null;
    if (pending != null) {
      availabilityStarted?.complete();
      return pending.future;
    }
    return true;
  }

  @override
  Future<void> saveDistributor(String distributor) async {}

  @override
  Future<void> register(
    String instance,
    List<String> features,
    String? messageForDistributor,
    String? vapid,
  ) async {
    registered.add(instance);
  }

  @override
  Future<void> unregister(String instance) async {
    unregistered.add(instance);
  }

  void emitEndpoint(String endpoint, String instance) =>
      newEndpoint!(PushEndpoint(endpoint, null), instance);
}

class ControlledWorkmanager extends WorkmanagerPlatform {
  final cancelled = <String>[];

  @override
  Future<void> initialize(
    Function callbackDispatcher, {
    bool isInDebugMode = false,
  }) async {}

  @override
  Future<void> cancelByUniqueName(String uniqueName) async {
    cancelled.add(uniqueName);
  }
}

Future<void> until(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 5));
  while (!condition() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  expect(
    condition(),
    isTrue,
    reason: 'Controlled plugin callback did not settle',
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late ControlledUnifiedPush push;
  late ControlledWorkmanager jobs;
  late UnifiedPushPlatform originalPush;
  late WorkmanagerPlatform originalJobs;
  const notifications = MethodChannel(
    'dexterous.com/flutter/local_notifications',
  );

  setUp(() async {
    originalPush = UnifiedPushPlatform.instance;
    // Instantiate the package once before installing its controlled boundary;
    // its constructor selects the host platform on the very first call.
    Workmanager();
    originalJobs = WorkmanagerPlatform.instance;
    push = ControlledUnifiedPush();
    jobs = ControlledWorkmanager();
    UnifiedPushPlatform.instance = push;
    WorkmanagerPlatform.instance = jobs;
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    AndroidFlutterLocalNotificationsPlugin.registerWith();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notifications, (call) async {
          if (call.method == 'initialize' ||
              call.method == 'requestNotificationsPermission') {
            return true;
          }
          return null;
        });
    await initPushCallbacks(onListChanged: () {});
  });

  tearDown(() {
    UnifiedPushPlatform.instance = originalPush;
    WorkmanagerPlatform.instance = originalJobs;
    debugDefaultTargetPlatformOverride = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(notifications, null);
  });

  test(
    'legacy authenticated session without sessionEpoch can enable UnifiedPush',
    () async {
      final h = await createAccountHarness();
      addTearDown(h.close);
      expect(h.session.prefs.getInt(Prefs.sessionEpoch), isNull);
      PushService.instance.attach(h.session);
      expect(await PushService.instance.enable(), PushMode.unifiedPush);
      final instance = h.session.prefs.getString(Prefs.pushInstance);
      expect(instance, isNotNull);
      expect(push.registered, [instance]);
      expect(h.session.prefs.getBool(Prefs.notifications), isTrue);
      expect(jobs.cancelled, ['shopbandit-poll']);
    },
  );

  test('enable waiting for distributor selection cannot register after disable and a newer enable', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    PushService.instance.attach(h.session);
    final gate = Completer<bool>();
    push.availability = gate;
    push.availabilityStarted = Completer<void>();
    final staleEnable = PushService.instance.enable();
    await push.availabilityStarted!.future;
    await PushService.instance.disable();
    expect(await PushService.instance.enable(), PushMode.unifiedPush);
    final current = h.session.prefs.getString(Prefs.pushInstance)!;
    gate.complete(true);
    expect(await staleEnable, PushMode.off);
    expect(push.registered, [current]);
    expect(h.session.prefs.getString(Prefs.pushInstance), current);
    expect(h.session.prefs.getBool(Prefs.notifications), isTrue);
  });

  test('resume waiting for distributor cannot register an old instance after disable and enable', () async {
    final h = await createAccountHarness();
    addTearDown(h.close);
    PushService.instance.attach(h.session);
    await PushService.instance.enable();
    final old = h.session.prefs.getString(Prefs.pushInstance)!;
    push.registered.clear();
    final gate = Completer<String?>();
    push.nextDistributor = gate;
    push.distributorStarted = Completer<void>();
    final staleResume = PushService.instance.resume();
    await push.distributorStarted!.future;
    await PushService.instance.disable();
    await PushService.instance.enable();
    final current = h.session.prefs.getString(Prefs.pushInstance)!;
    expect(current, isNot(old));
    gate.complete('test.distributor');
    await staleResume;
    expect(push.registered, [current]);
  });

  test('late endpoint callback from retired instance is rejected while current callback still works', () async {
    final requests = <http.Request>[];
    final h = await createAccountHarness(
      request: (r) async {
        requests.add(r);
        return http.Response(
          jsonEncode({'id': 'endpoint0000001', 'user': accountUser}),
          200,
        );
      },
    );
    addTearDown(h.close);
    PushService.instance.attach(h.session);
    await PushService.instance.enable();
    final old = h.session.prefs.getString(Prefs.pushInstance)!;
    await PushService.instance.disable();
    await PushService.instance.enable();
    final current = h.session.prefs.getString(Prefs.pushInstance)!;
    push.emitEndpoint('https://push.example.test/retired-capability', old);
    push.emitEndpoint('https://push.example.test/current-capability', current);
    await until(() => h.session.prefs.getString(Prefs.pushRecords) != null);
    expect(requests, hasLength(1));
    expect(requests.single.method, 'POST');
    expect(
      (jsonDecode(requests.single.body)
          as Map<String, dynamic>)['endpoint_url'],
      'https://push.example.test/current-capability',
    );
  });

  test('endpoint callback paused in old cleanup cannot create after disable and enable', () async {
    final requests = <http.Request>[];
    final deleting = Completer<void>();
    final deletion = Completer<http.Response>();
    final h = await createAccountHarness(
      request: (r) async {
        requests.add(r);
        if (r.method == 'DELETE') {
          if (!deleting.isCompleted) deleting.complete();
          return deletion.future;
        }
        return http.Response(
          jsonEncode({'id': 'endpointnew0001', 'user': accountUser}),
          200,
        );
      },
    );
    addTearDown(h.close);
    PushService.instance.attach(h.session);
    await PushService.instance.enable();
    final old = h.session.prefs.getString(Prefs.pushInstance)!;
    final identity = jsonEncode([accountServer, accountUser]);
    await h.session.prefs.setString(
      Prefs.pushRecords,
      jsonEncode({identity: 'endpointold0001'}),
    );
    push.emitEndpoint('https://push.example.test/retired-capability', old);
    await deleting.future;
    final disabling = PushService.instance.disable();
    await until(
      () =>
          h.session.prefs.getBool(Prefs.notifications) == false &&
          h.session.prefs.getString(Prefs.pushInstance) == null,
    );
    await PushService.instance.enable();
    final current = h.session.prefs.getString(Prefs.pushInstance)!;
    deletion.complete(http.Response('', 204));
    await disabling;
    // Enqueuing the current callback also proves the serialized older callback
    // has finished before the final assertion examines all HTTP requests.
    push.emitEndpoint('https://push.example.test/current-capability', current);
    await until(() => requests.any((r) => r.method == 'POST'));
    expect(requests.where((r) => r.method == 'POST'), hasLength(1));
    final body = jsonDecode(requests.last.body) as Map<String, dynamic>;
    expect(
      body['endpoint_url'],
      'https://push.example.test/current-capability',
    );
    expect(push.registered, [old, current]);
    await until(
      () => (h.session.prefs.getString(Prefs.pushRecords) ?? '').contains(
        'endpointnew0001',
      ),
    );
  });
}
