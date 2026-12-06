import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:drift_flutter/drift_flutter.dart';

part 'db.g.dart';

/// Local mirror of the server collection `catalog_items`.
class CatalogItems extends Table {
  TextColumn get id => text()();
  TextColumn get household => text()();
  TextColumn get name => text()();
  TextColumn get nameNormalized => text()();
  IntColumn get purchaseCount => integer().withDefault(const Constant(0))();
  DateTimeColumn get lastPurchased => dateTime().nullable()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get category => text().withDefault(const Constant(''))();
  BoolColumn get categoryManual =>
      boolean().withDefault(const Constant(false))();
  IntColumn get categoryVersion => integer().withDefault(const Constant(0))();

  /// Server `updated` (PocketBase date string), empty until first sync.
  TextColumn get updated => text().withDefault(const Constant(''))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Local mirror of the server collection `list_entries`.
class ListEntries extends Table {
  TextColumn get id => text()();
  TextColumn get household => text()();
  TextColumn get catalogItem => text()();
  TextColumn get quantity => text().withDefault(const Constant(''))();
  TextColumn get addedBy => text().withDefault(const Constant(''))();
  BoolColumn get checked => boolean().withDefault(const Constant(false))();
  DateTimeColumn get checkedAt => dateTime().nullable()();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  DateTimeColumn get createdAt => dateTime()();
  TextColumn get updated => text().withDefault(const Constant(''))();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Household members (users visible to the current user).
class Members extends Table {
  TextColumn get id => text()();
  TextColumn get name => text()();
  TextColumn get household => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// Pending local changes, pushed in order (see SyncService).
class Outbox extends Table {
  IntColumn get seq => integer().autoIncrement()();
  TextColumn get collection => text()();
  TextColumn get recordId => text()();

  /// `create` or `update`
  TextColumn get op => text()();

  /// JSON body for the PocketBase request.
  TextColumn get payload => text()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  DateTimeColumn get notBefore => dateTime().nullable()();
}

/// Small key/value store for sync cursors.
class Meta extends Table {
  TextColumn get key => text()();
  TextColumn get value => text()();

  @override
  Set<Column<Object>> get primaryKey => {key};
}

class Categories extends Table {
  TextColumn get id => text()();
  TextColumn get household => text()();
  TextColumn get key => text()();
  TextColumn get name => text().withDefault(const Constant(''))();
  BoolColumn get isDefault => boolean().withDefault(const Constant(false))();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  TextColumn get icon => text().withDefault(const Constant('category'))();
  TextColumn get color => text().withDefault(const Constant(''))();
  BoolColumn get deleted => boolean().withDefault(const Constant(false))();
  TextColumn get updated => text().withDefault(const Constant(''))();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {household, key},
  ];
}

@DriftDatabase(
  tables: [CatalogItems, ListEntries, Members, Outbox, Meta, Categories],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase([QueryExecutor? executor])
    : super(executor ?? driftDatabase(name: 'shopbandit'));

  @override
  int get schemaVersion => 3;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createArchives();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(categories);
        await m.addColumn(catalogItems, catalogItems.category);
        await m.addColumn(catalogItems, catalogItems.categoryManual);
        await m.addColumn(catalogItems, catalogItems.categoryVersion);
      }
      if (from < 3) await _createArchives();
    },
  );

  // Deliberately outside Drift's active tables: archives must never be exposed
  // through household providers, or deleted by clearAll(). No credentials.
  Future<void> _createArchives() => customStatement('''
    CREATE TABLE session_archives (
      identity TEXT NOT NULL PRIMARY KEY,
      version INTEGER NOT NULL,
      payload TEXT NOT NULL
    )
  ''');

  String _identity(String server, String user, String household) =>
      jsonEncode([server, user, household]);

  /// Preserve the entire dependency graph and FIFO queue in one transaction.
  /// A failure rolls back: active data is retained and cannot be silently lost.
  Future<void> archiveActive(String server, {bool discard = false}) =>
      transaction(() async {
        if (!discard && await pendingCount() > 0) {
          final owner = await getMeta('user');
          final home = await getMeta('household');
          if (owner == null || owner.isEmpty || home == null || home.isEmpty) {
            throw StateError('unowned_pending_data');
          }
          final identity = _identity(
            await getMeta('server') ?? server,
            owner,
            home,
          );
          final existing = await customSelect(
            'SELECT identity FROM session_archives WHERE identity = ?',
            variables: [Variable(identity)],
          ).get();
          if (existing.isNotEmpty) throw StateError('archive_conflict');
          final snapshot = <String, Object?>{};
          for (final table in allTables) {
            snapshot[table.actualTableName] = (await customSelect(
              'SELECT * FROM "${table.actualTableName}"',
            ).get()).map((r) => r.data).toList();
          }
          await customStatement(
            'INSERT INTO session_archives (identity, version, payload) VALUES (?, 1, ?)',
            [identity, jsonEncode(snapshot)],
          );
        }
        await clearAll();
      });

  /// Call only after a successful online login has established this identity.
  Future<void> activateIdentity(
    String server,
    String user,
    String household, {
    bool restore = false,
  }) => transaction(() async {
    final oldServer = await getMeta('server');
    final same =
        await getMeta('user') == user &&
        await getMeta('household') == household &&
        (oldServer == null || oldServer == server);
    if (!same) await archiveActive(oldServer ?? server);
    if (restore) {
      final archives = await customSelect(
        'SELECT version, payload FROM session_archives WHERE identity = ?',
        variables: [Variable(_identity(server, user, household))],
      ).get();
      if (archives.isNotEmpty) {
        if (await pendingCount() != 0 ||
            archives.single.read<int>('version') != 1) {
          throw StateError('archive_conflict');
        }
        final snapshot = jsonDecode(
          archives.single.read<String>('payload'),
        ) as Map<String, dynamic>;
        await clearAll();
        for (final table in allTables) {
          final name = table.actualTableName;
          final columns = (await customSelect(
            'PRAGMA table_info("$name")',
          ).get()).map((r) => r.read<String>('name')).toSet();
          for (final row in (snapshot[name] as List)) {
            final data = (row as Map).cast<String, Object?>();
            if (data.isEmpty || !columns.containsAll(data.keys)) {
              throw StateError('archive_schema');
            }
            final names = data.keys.map((k) => '"$k"').join(',');
            final slots = List.filled(data.length, '?').join(',');
            await customStatement(
              'INSERT INTO "$name" ($names) VALUES ($slots)',
              data.values.toList(),
            );
          }
        }
        await customStatement(
          'DELETE FROM session_archives WHERE identity = ?',
          [_identity(server, user, household)],
        );
      }
    }
    await setMeta('server', server);
    await setMeta('user', user);
    await setMeta('household', household);
  });

  Future<String?> getMeta(String key) async => (await (select(
    meta,
  )..where((m) => m.key.equals(key))).getSingleOrNull())?.value;

  Future<void> setMeta(String key, String value) =>
      into(meta)
          .insertOnConflictUpdate(MetaCompanion.insert(key: key, value: value));

  /// Drops all household data (used on logout and household switch).
  Future<void> clearAll() => transaction(() async {
    for (final t in allTables) {
      await delete(t).go();
    }
  });

  Future<int> pendingCount() async {
    final c = outbox.seq.count();
    return (await (selectOnly(outbox)..addColumns([c])).getSingle()).read(c) ??
        0;
  }

  Stream<int> watchPendingCount() {
    final c = outbox.seq.count();
    return (selectOnly(
      outbox,
    )..addColumns([c])).watchSingle().map((r) => r.read(c) ?? 0);
  }

  Future<Set<String>> pendingRecordIds() async =>
      (await select(outbox).get()).map((o) => o.recordId).toSet();
}
