import 'dart:io';
import 'package:sqlite3/sqlite3.dart';
import 'package:test/test.dart';

import 'package:hospital_backend/db.dart';

/// Lookup indexes are created at startup, on new and older databases.
void main() {
  Set<String> indexNames(Database db) => db
      .select("SELECT name FROM sqlite_master WHERE type = 'index';")
      .map((r) => r['name'] as String)
      .toSet();

  test('a new database has every lookup index', () {
    final appDb = AppDatabase.open(path: ':memory:');
    addTearDown(appDb.close);
    expect(indexNames(appDb.db), containsAll(AppDatabase.indexes.keys));
  });

  test('the indexes are used by the common lookups', () {
    final appDb = AppDatabase.open(path: ':memory:');
    addTearDown(appDb.close);
    String plan(String sql) =>
        appDb.db.select('EXPLAIN QUERY PLAN $sql').map((r) => r['detail']).join(' | ');
    expect(plan("SELECT * FROM patient_movements WHERE pid = 'P1'"), contains('idx_movements_pid'));
    expect(plan('SELECT * FROM payments WHERE invoice_id = 1'), contains('idx_payments_invoice'));
    expect(plan('SELECT * FROM invoice_items WHERE invoice_id = 1'), contains('idx_invoice_items_invoice'));
    expect(plan("SELECT * FROM invoices WHERE pid = 'P1' ORDER BY created_at"), contains('idx_invoices_pid'));
    expect(plan("SELECT * FROM lab_orders WHERE pid = 'P1'"), contains('idx_lab_orders'));
  });

  test('an older database without the indexes gets them, and reopening is harmless', () async {
    final dir = await Directory.systemTemp.createTemp('hospital_idx_');
    addTearDown(() => dir.delete(recursive: true));
    final path = '${dir.path}/old.db';
    final first = AppDatabase.open(path: path);
    for (final name in AppDatabase.indexes.keys) {
      first.db.execute('DROP INDEX $name;');
    }
    first.db.execute("INSERT INTO patients (pid, p_name) VALUES ('P1', 'Ali');");
    first.close();

    final again = AppDatabase.open(path: path);
    expect(indexNames(again.db), containsAll(AppDatabase.indexes.keys));
    expect(again.db.select('SELECT p_name FROM patients;').single['p_name'], 'Ali');
    again.close();
    AppDatabase.open(path: path).close();
  });
}
