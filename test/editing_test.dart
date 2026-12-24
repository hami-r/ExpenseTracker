import 'dart:io';

import 'package:expense_tracker_ai/database/database_helper.dart';
import 'package:expense_tracker_ai/database/services/budget_service.dart';
import 'package:expense_tracker_ai/models/budget.dart';
import 'package:expense_tracker_ai/providers/profile_provider.dart';
import 'package:expense_tracker_ai/screens/edit_expense_screen.dart';
import 'package:expense_tracker_ai/screens/edit_split_expense_screen.dart';
import 'package:expense_tracker_ai/screens/update_reimbursement_screen.dart';
import 'package:expense_tracker_ai/utils/amount_format.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('expense_editing_test');
    await databaseFactory.setDatabasesPath(dir.path);
  });

  tearDown(() async {
    await helper.close();
    dir.deleteSync(recursive: true);
  });

  // The database runs in real time, which testWidgets otherwise pauses.
  Future<T> db<T>(WidgetTester tester, Future<T> Function(Database) run) async {
    return (await tester.runAsync(() async => run(await helper.database))) as T;
  }

  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 6; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 30)),
      );
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1080, 4000);
    tester.view.devicePixelRatio = 2;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ProfileProvider(),
        child: MaterialApp(
          theme: ThemeData(cardTheme: const CardThemeData(color: Colors.white)),
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(builder: (_) => screen),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await settle(tester);
  }

  Future<int> addExpense(
    WidgetTester tester, {
    int? category,
    int? payment,
    double amount = 80,
    bool split = false,
  }) => db(
    tester,
    (db) => db.insert('transactions', {
      'user_id': 1,
      'profile_id': 1,
      'category_id': category,
      'payment_method_id': payment,
      'amount': amount,
      'transaction_date': '2026-12-20T10:00:00',
      'note': 'old',
      'is_split': split ? 1 : 0,
    }),
  );

  Future<Map<String, Object?>> expense(WidgetTester tester) =>
      db(tester, (db) async => (await db.query('transactions')).first);

  Map<String, dynamic> details(int id, {int? category, int? payment}) => {
    'id': id,
    'userId': 1,
    'amount': 80.0,
    'categoryId': category,
    'paymentMethodId': payment,
    'note': 'old',
    'date': DateTime(2026, 12, 20),
  };

  /// Removes category 5 and adds a removed payment method. Returns its id.
  Future<int> removeCategoryAndPayment(WidgetTester tester) => db(tester, (
    db,
  ) async {
    await db.update('categories', {'is_active': 0}, where: 'category_id = 5');
    return db.insert('payment_methods', {
      'user_id': 1,
      'profile_id': 1,
      'name': 'Old card',
      'type': 'card',
      'is_active': 0,
    });
  });

  group('editing an expense', () {
    testWidgets('keeps a removed category and payment method', (tester) async {
      final payment = await removeCategoryAndPayment(tester);
      final id = await addExpense(tester, category: 5, payment: payment);
      await open(
        tester,
        EditExpenseScreen(
          transaction: details(id, category: 5, payment: payment),
        ),
      );
      expect(find.text('Old card'), findsOneWidget);

      await tester.tap(find.text('Save Changes'));
      await settle(tester);
      expect(find.text('Open'), findsOneWidget);
      final saved = await expense(tester);
      expect(saved['category_id'], 5);
      expect(saved['payment_method_id'], payment);
    });

    testWidgets('leaves a missing category and payment method empty', (
      tester,
    ) async {
      final id = await addExpense(tester);
      await open(tester, EditExpenseScreen(transaction: details(id)));
      await tester.tap(find.text('Save Changes'));
      await settle(tester);
      expect(find.text('Open'), findsOneWidget);
      final saved = await expense(tester);
      expect(saved['category_id'], isNull);
      expect(saved['payment_method_id'], isNull);
    });

    testWidgets('can still change the payment method', (tester) async {
      final payment = await removeCategoryAndPayment(tester);
      final id = await addExpense(tester, category: 5, payment: payment);
      await open(
        tester,
        EditExpenseScreen(
          transaction: details(id, category: 5, payment: payment),
        ),
      );
      await tester.tap(find.text('Cash'));
      await tester.pump();
      await tester.tap(find.text('Save Changes'));
      await settle(tester);
      final saved = await expense(tester);
      expect(saved['category_id'], 5);
      expect(saved['payment_method_id'], 1);
    });

    testWidgets('split keeps paise and a removed payment method', (
      tester,
    ) async {
      final payment = await removeCategoryAndPayment(tester);
      final id = await addExpense(
        tester,
        category: 1,
        payment: payment,
        amount: 100,
        split: true,
      );
      await db(tester, (db) async {
        for (final amount in [60.5, 39.5]) {
          await db.insert('split_items', {
            'transaction_id': id,
            'name': 'Item $amount',
            'category_id': 1,
            'amount': amount,
          });
        }
      });
      await open(
        tester,
        EditSplitExpenseScreen(
          transaction: {
            ...details(id, category: 1, payment: payment),
            'amount': 100.0,
          },
        ),
      );
      await tester.tap(find.textContaining('Save').last);
      await settle(tester);
      final items = await db(tester, (db) => db.query('split_items'));
      expect(items.map((item) => item['amount']), [60.5, 39.5]);
      expect((await expense(tester))['payment_method_id'], payment);
    });
  });

  testWidgets('reimbursement keeps paise and saves the payment method', (
    tester,
  ) async {
    final id = await db(
      tester,
      (db) => db.insert('reimbursements', {
        'user_id': 1,
        'profile_id': 1,
        'source_name': 'Office',
        'amount': 100.4,
        'total_reimbursed': 0,
        'status': 'pending',
        'is_deleted': 0,
      }),
    );
    await db(
      tester,
      (db) => db.insert('payment_methods', {
        'user_id': 1,
        'profile_id': 1,
        'name': 'My bank',
        'type': 'bank',
        'is_active': 1,
        'display_order': 9,
      }),
    );
    await open(tester, UpdateReimbursementScreen(reimbursementId: id));
    expect(find.text('100.40'), findsOneWidget);
    expect(find.text('Cash'), findsOneWidget);

    await tester.tap(find.text('Payment Method'));
    await settle(tester);
    await tester.tap(find.text('My bank'));
    await settle(tester);
    expect(find.text('My bank'), findsOneWidget);

    await tester.tap(find.text('Confirm Settlement'));
    await settle(tester);
    final payment = await db(
      tester,
      (db) async => (await db.query('reimbursement_payments')).single,
    );
    expect(payment['payment_amount'], 100.4);
    expect(payment['payment_method_id'], 2);
    final claim = await db(
      tester,
      (db) async => (await db.query('reimbursements')).single,
    );
    expect(claim['status'], 'completed');
  });

  test('a new budget reaches later months that were already opened', () async {
    final service = BudgetService();
    Budget budget(int category, double amount, {int profileId = 1}) => Budget(
      userId: 1,
      profileId: profileId,
      categoryId: category,
      amount: amount,
      month: 12,
      year: 2026,
    );
    Future<Map<int?, double>> amounts(int month, int year, int profile) async =>
        {
          for (final b in await service.getBudgets(
            1,
            month,
            year,
            profileId: profile,
          ))
            b.categoryId: b.amount,
        };

    await service.saveBudget(budget(1, 100));
    await service.saveBudget(budget(3, 50, profileId: 2));
    await amounts(11, 2026, 1);
    await amounts(1, 2027, 1);
    await amounts(1, 2027, 2);

    await service.saveBudget(budget(2, 200));
    await service.saveBudget(budget(2, 250));

    expect(await amounts(1, 2027, 1), {1: 100, 2: 250});
    expect(await amounts(11, 2026, 1), isEmpty);
    expect(await amounts(1, 2027, 2), {3: 50});
  });

  test('editable amounts keep paise', () {
    expect(amountToInput(100), '100');
    expect(amountToInput(100.4), '100.40');
    expect(amountToInput(0.05), '0.05');
    expect(amountToInput(1200000), '1200000');
  });
}
