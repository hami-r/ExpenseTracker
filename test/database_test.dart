import 'dart:io';

import 'package:expense_tracker_ai/database/database_helper.dart';
import 'package:expense_tracker_ai/database/services/budget_service.dart';
import 'package:expense_tracker_ai/database/services/payment_method_service.dart';
import 'package:expense_tracker_ai/database/services/profile_service.dart';
import 'package:expense_tracker_ai/database/services/split_transaction_service.dart';
import 'package:expense_tracker_ai/models/budget.dart';
import 'package:expense_tracker_ai/models/profile.dart';
import 'package:expense_tracker_ai/models/split_item.dart';
import 'package:expense_tracker_ai/models/transaction.dart' as model;
import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  final helper = DatabaseHelper.instance;
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('expense_tracker_test');
    await databaseFactory.setDatabasesPath(dir.path);
  });

  tearDown(() async {
    await helper.close();
    await dir.delete(recursive: true);
  });

  Future<int> count(String table, [String? where]) async {
    final db = await helper.database;
    final rows = await db.query(table, where: where);
    return rows.length;
  }

  Future<int> addSplit({int profileId = 1, double amount = 100}) {
    return SplitTransactionService().createSplitTransaction(
      model.Transaction(
        userId: 1,
        categoryId: 1,
        paymentMethodId: 1,
        amount: amount,
        transactionDate: DateTime(2026, 12, 25),
        isSplit: true,
      ),
      [
        SplitItem(transactionId: 0, name: 'A', categoryId: 1, amount: 60),
        SplitItem(transactionId: 0, name: 'B', categoryId: 2, amount: 40),
      ],
      profileId: profileId,
    );
  }

  Future<int> addProfile(String name) => ProfileService().createProfile(
    Profile(userId: 1, name: name, currencyId: 2),
  );

  Budget budget(int profileId, double amount) => Budget(
    userId: 1,
    profileId: profileId,
    categoryId: 1,
    amount: amount,
    month: 12,
    year: 2026,
  );

  /// Copies the live database to a file, optionally changing the copy.
  Future<String> makeBackup([Future<void> Function(Database)? change]) async {
    await helper.close();
    final path = '${dir.path}/backup.db';
    await File(await helper.databaseFilePath).copy(path);
    if (change != null) {
      final db = await openDatabase(path, singleInstance: false);
      await change(db);
      await db.close();
    }
    return path;
  }

  group('default payment method', () {
    test('a fresh install has Cash', () async {
      final methods = await PaymentMethodService().getAllPaymentMethods(
        1,
        profileId: 1,
      );
      expect(methods.single.name, 'Cash');
      expect(methods.single.isPrimary, isTrue);
    });

    test('a new profile has its own Cash', () async {
      final id = await addProfile('US');
      final methods = await PaymentMethodService().getAllPaymentMethods(
        1,
        profileId: id,
      );
      expect(methods.single.name, 'Cash');
    });
  });

  group('deleting', () {
    test('a split expense removes its items', () async {
      final id = await addSplit();
      expect(await count('split_items'), 2);
      await SplitTransactionService().deleteSplitTransaction(id);
      expect(await count('split_items'), 0);
    });

    test('a profile removes its data and leaves others alone', () async {
      final other = await addProfile('US');
      await addSplit();
      await addSplit(profileId: other);
      await BudgetService().saveBudget(budget(1, 5000));
      await BudgetService().saveBudget(budget(other, 200));
      final db = await helper.database;
      for (final profileId in [1, other]) {
        final loanId = await db.insert('loans', {
          'user_id': 1,
          'profile_id': profileId,
          'lender_name': 'Bank',
          'loan_type': 'personal',
          'principal_amount': 1000,
          'start_date': '2026-01-01',
        });
        await db.insert('loan_payments', {
          'loan_id': loanId,
          'payment_amount': 10,
          'payment_date': '2026-02-01',
        });
      }

      await ProfileService().deleteProfile(other);

      for (final table in [
        'transactions',
        'budgets',
        'loans',
        'payment_methods',
      ]) {
        expect(await count(table, 'profile_id = $other'), 0, reason: table);
        expect(await count(table, 'profile_id = 1'), 1, reason: table);
      }
      expect(await count('split_items'), 2);
      expect(await count('loan_payments'), 1);
      expect(await count('profiles'), 1);
    });
  });

  test(
    'upgrading separates budgets by profile and adds missing Cash',
    () async {
      final other = await addProfile('US');
      await BudgetService().saveBudget(budget(1, 5000));
      final path = await makeBackup((db) async {
        // The shape left behind on installs that began before version 5.
        await db.execute('ALTER TABLE budgets RENAME TO b');
        await db.execute('''
        CREATE TABLE budgets (
          budget_id INTEGER PRIMARY KEY AUTOINCREMENT,
          user_id INTEGER NOT NULL, category_id INTEGER, amount REAL NOT NULL,
          month INTEGER NOT NULL, year INTEGER NOT NULL,
          created_at TEXT, updated_at TEXT, profile_id INTEGER DEFAULT 1,
          UNIQUE(user_id, category_id, month, year)
        )
      ''');
        await db.execute('''
        INSERT INTO budgets SELECT budget_id, user_id, category_id, amount,
          month, year, created_at, updated_at, profile_id FROM b
      ''');
        await db.execute('DROP TABLE b');
        await db.delete('payment_methods', where: 'profile_id = $other');
        await db.setVersion(13);
      });

      await helper.replaceWith(path);
      await BudgetService().saveBudget(budget(other, 200));

      final db = await helper.database;
      final rows = await db.query('budgets', orderBy: 'profile_id');
      expect(rows.map((r) => r['amount']), [5000.0, 200.0]);
      expect(await count('payment_methods', 'profile_id = 1'), 1);
      expect(await count('payment_methods', 'profile_id = $other'), 1);
    },
  );

  group('restore', () {
    test('replaces the data and the app keeps working', () async {
      await addSplit(amount: 777);
      final path = await makeBackup();
      await addSplit(amount: 1);

      await helper.replaceWith(path);

      final db = await helper.database;
      final rows = await db.query('transactions');
      expect(rows.single['amount'], 777.0);
      await addSplit();
      expect(await count('transactions'), 2);
      final leftovers = dir.listSync().map((f) => f.path.split('/').last);
      expect(leftovers.toSet(), {'expense_tracker.db', 'backup.db'});
    });

    Future<void> expectRejected(String path) async {
      await expectLater(helper.replaceWith(path), throwsException);
      final db = await helper.database;
      expect((await db.query('transactions')).single['amount'], 777.0);
    }

    test('rejects a file that is not a database', () async {
      await addSplit(amount: 777);
      final file = File('${dir.path}/photo.jpg')..writeAsStringSync('nope');
      await expectRejected(file.path);
    });

    test('rejects a database from another app', () async {
      await addSplit(amount: 777);
      final path = '${dir.path}/other.db';
      final db = await openDatabase(
        path,
        version: 1,
        onCreate: (db, _) {
          return db.execute('CREATE TABLE notes (id INTEGER)');
        },
      );
      await db.close();
      await expectRejected(path);
    });

    test('rejects a backup from a newer version', () async {
      await addSplit(amount: 777);
      await expectRejected(await makeBackup((db) => db.setVersion(99)));
    });

    test('puts the old data back if the upgrade fails', () async {
      await addSplit(amount: 777);
      // Claims to be version 1 but already has the newer columns.
      await expectRejected(await makeBackup((db) => db.setVersion(1)));
    });
  });
}
