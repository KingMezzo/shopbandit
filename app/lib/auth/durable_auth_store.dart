import 'dart:convert';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:pocketbase/pocketbase.dart';

const authStorageKey = 'pb_auth';

/// AuthStore's synchronous API must not hide completion/errors of disk writes.
/// A retired store ignores late SDK responses, including authRefresh responses.
class DurableAuthStore extends AuthStore {
  DurableAuthStore(this.secure, this.server, {String? initial}) {
    if (initial == null || initial.isEmpty) return;
    try {
      final data = jsonDecode(initial) as Map<String, dynamic>;
      // Legacy records belong to the currently configured server only.
      if (data['server'] != null && data['server'] != server) return;
      super.save(
        data['token'] as String,
        RecordModel.fromJson(data['model'] as Map<String, dynamic>),
      );
    } catch (_) {
      // Corrupt local credentials never establish a session.
    }
  }

  final FlutterSecureStorage secure;
  final String server;
  Future<void> _tail = Future.value();
  Object? _failure;
  bool _enabled = true;

  @override
  void save(String newToken, RecordModel? newRecord) {
    if (!_enabled) return;
    super.save(newToken, newRecord);
    final value = jsonEncode({
      'server': server,
      'token': newToken,
      'model': newRecord,
    });
    _queue(() => secure.write(key: authStorageKey, value: value));
  }

  @override
  void clear() {
    super.clear();
    if (_enabled) _queue(() => secure.delete(key: authStorageKey));
  }

  void _queue(Future<void> Function() action) {
    _tail = _tail.then((_) async {
      if (!_enabled) return;
      try {
        await action();
        _failure = null;
      } catch (_) {
        _failure = StateError('auth_storage');
      }
    });
  }

  Future<void> flush() async {
    await _tail;
    if (_failure != null) throw StateError('auth_storage');
  }

  void retire() {
    _enabled = false;
    super.clear();
  }

  Future<void> erase() async {
    retire();
    await _tail; // An already running save must finish BEFORE the deletion.
    await secure.delete(key: authStorageKey);
  }
}
