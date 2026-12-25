import 'dart:io';

import 'package:expense_tracker_ai/database/database_helper.dart';
import 'package:expense_tracker_ai/database/services/all_transactions_service.dart';
import 'package:expense_tracker_ai/database/services/budget_service.dart';
import 'package:expense_tracker_ai/database/services/transaction_service.dart';
import 'package:expense_tracker_ai/models/budget.dart';
import 'package:expense_tracker_ai/models/month_status.dart';
import 'package:expense_tracker_ai/providers/profile_provider.dart';
import 'package:expense_tracker_ai/providers/theme_provider.dart';
import 'package:expense_tracker_ai/screens/home_screen.dart';
import 'package:expense_tracker_ai/screens/set_budget_screen.dart';
import 'package:expense_tracker_ai/providers/app_lock_controller.dart';
import 'package:expense_tracker_ai/utils/amount_format.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  final expenses = TransactionService();
  final list = AllTransactionsService();
  late Directory dir;
  late int user;
  late int food;
  late int travel;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('expense_ux_test');
    await databaseFactory.setDatabasesPath(dir.path);
    final db = await helper.database;
    final users = await db.query('users');
    user = users.isNotEmpty
        ? users.first['user_id'] as int
        : await db.insert('users', {'name': 'Test'});
    food = await db.insert('categories', {
      'user_id': user,
      'name': 'Snacks',
      'icon_name': 'restaurant_rounded',
    });
    travel = await db.insert('categories', {
      'user_id': user,
      'name': 'Trips',
      'icon_name': 'flight_rounded',
    });
  });

  tearDown(() async {
    await helper.close();
    dir.deleteSync(recursive: true);
  });

  Future<int> add(
    String? note,
    double amount, {
    int? category,
    DateTime? date,
    bool split = false,
  }) async {
    final db = await helper.database;
    return db.insert('transactions', {
      'user_id': user,
      'profile_id': 1,
      'category_id': split ? null : category ?? food,
      'amount': amount,
      'note': note,
      'is_split': split ? 1 : 0,
      'transaction_date': (date ?? DateTime.now()).toIso8601String(),
    });
  }

  group('money', () {
    test('shows paise only when there are some', () {
      const money = MoneyFormat('₹');
      expect(money.format(333), '₹333');
      expect(money.format(77.5), '₹77.50');
      expect(money.format(0), '₹0');
      expect(money.format(-0.001), '₹0');
      expect(money.format(-1234.5), '-₹1,234.50');
    });

    test('groups in lakhs for rupees and thousands for others', () {
      expect(const MoneyFormat('₹').format(12345678), '₹1,23,45,678');
      expect(const MoneyFormat('₹').format(123456.05), '₹1,23,456.05');
      expect(const MoneyFormat(r'$').format(12345678), r'$12,345,678');
    });

    test('is short on chart bars', () {
      const money = MoneyFormat('₹');
      expect(money.compact(950.4), '₹950');
      expect(money.compact(999.6), '₹1K');
      expect(money.compact(4890), '₹4.9K');
      expect(money.compact(120000), '₹1.2L');
      expect(money.compact(20000000), '₹2Cr');
    });
  });

  group('this month', () {
    MonthStatus status({
      double budget = 0,
      double onBudget = 0,
      double spent = 0,
      double last = 0,
      DateTime? today,
    }) => MonthStatus.of(
      budget: budget,
      spentOnBudget: onBudget,
      spent: spent,
      lastMonthSoFar: last,
      today: today ?? DateTime(2026, 12, 25),
      money: const MoneyFormat('₹'),
    );

    test('says what is left of the budget', () {
      final s = status(budget: 10000, onBudget: 5900, spent: 5900);
      expect(s.title, '₹4,100 left of ₹10,000');
      expect(s.detail, '6 days to go after today');
      expect(s.used, closeTo(0.59, 0.001));
    });

    test('says how far over, and what is not counted', () {
      final s = status(budget: 1000, onBudget: 1300, spent: 1800);
      expect(s.title, '₹300 over your ₹1,000 budget');
      expect(s.isOver, isTrue);
      expect(s.used, 1);
      expect(s.detail, contains('₹500'));
    });

    test('compares with last month without a budget', () {
      expect(status(spent: 1200, last: 1000).title, '20% more than last month');
      expect(status(spent: 500, last: 1000).title, '50% less than last month');
      expect(
        status(spent: 1000, last: 1000).title,
        'About the same as last month',
      );
    });

    test('asks for a budget when there is nothing to compare', () {
      expect(status(spent: 50).detail, contains('Set a budget'));
    });
  });

  group('repeat and delete', () {
    test('repeats a split expense with its items, dated now', () async {
      final db = await helper.database;
      final id = await add('Lunch', 300, split: true, date: DateTime(2026, 1));
      for (final amount in [100, 200]) {
        await db.insert('split_items', {
          'transaction_id': id,
          'name': 'Item $amount',
          'amount': amount,
          'category_id': food,
        });
      }
      final copy = await expenses.repeatExpense(id, now: DateTime(2026, 5, 2));
      final row = (await expenses.getTransactionById(copy))!;
      expect(copy, isNot(id));
      expect(row.amount, 300);
      expect(row.transactionDate, DateTime(2026, 5, 2));
      final items = await db.query(
        'split_items',
        where: 'transaction_id = ?',
        whereArgs: [copy],
      );
      expect(items.map((i) => i['name']), ['Item 100', 'Item 200']);
    });

    test('undoing a delete brings every row back unchanged', () async {
      final db = await helper.database;
      final id = await add('Lunch', 300, split: true);
      await db.insert('split_items', {
        'transaction_id': id,
        'name': 'Dosa',
        'amount': 300,
        'category_id': food,
      });
      final before = [
        await db.query('transactions'),
        await db.query('split_items'),
      ];
      final deleted = await expenses.removeExpense(id);
      expect(await db.query('transactions'), isEmpty);
      expect(await db.query('split_items'), isEmpty);
      await expenses.restoreExpense(deleted);
      expect([
        await db.query('transactions'),
        await db.query('split_items'),
      ], before);
    });
  });

  group('search', () {
    Future<List<String>> find(String text) async => [
      for (final t in await list.getTransactions(profileId: 1, search: text))
        t.title,
    ];

    test('finds notes, categories and split items', () async {
      final db = await helper.database;
      await add('Milk at DMart', 60);
      await add('Petrol', 500, category: travel);
      final split = await add('Weekend', 90, split: true);
      await db.insert('split_items', {
        'transaction_id': split,
        'name': 'Popcorn',
        'amount': 90,
      });
      expect(await find('dmart'), ['Milk at DMart']);
      expect(await find('dmart milk'), ['Milk at DMart']);
      expect(await find('trips'), ['Petrol']);
      expect(await find('popcorn'), ['Weekend']);
      expect(await find('nothing'), isEmpty);
      expect(await find(' '), hasLength(3));
    });

    test('treats % and quotes as ordinary text', () async {
      await add('50% off shoes', 700);
      await add("Joe's cafe", 80);
      expect(await find('%'), ['50% off shoes']);
      expect(await find('_'), isEmpty);
      expect(await find("joe's"), ["Joe's cafe"]);
    });

    test('adds up what was spent, past the first page', () async {
      for (var i = 0; i < 25; i++) {
        await add('Tea', 10);
      }
      await add('Petrol', 500);
      final totals = await list.getTotals(profileId: 1, search: 'tea');
      expect(totals.count, 25);
      expect(totals.spent, 250);
    });

    test('gives each expense the icon of its category', () async {
      await add('Petrol', 500, category: travel);
      final item = (await list.getTransactions(profileId: 1)).single;
      expect(item.iconName, 'flight_rounded');
    });
  });

  group('budget suggestions', () {
    final now = DateTime(2026, 12, 10);

    test('average the months with expenses and round down', () async {
      await add('a', 4800, date: DateTime(2026, 11, 5));
      await add('b', 5000, date: DateTime(2026, 10, 5));
      await add('c', 9000, date: DateTime(2026, 12, 5)); // This month.
      await add('d', 100, category: travel, date: DateTime(2026, 11, 6));
      final all = await BudgetService().getSuggestions(
        user,
        profileId: 1,
        now: now,
      );
      expect(all.map((s) => s.categoryId), [food, travel]);
      expect(all.first.usual, 4900);
      expect(all.first.limit, 4500);
      expect(all.last.usual, 50);
      expect(all.last.limit, 40);
    });

    test('leave out categories that have a budget', () async {
      await add('a', 4800, date: DateTime(2026, 11, 5));
      final all = await BudgetService().getSuggestions(
        user,
        profileId: 1,
        budgeted: {food},
        now: now,
      );
      expect(all, isEmpty);
    });

    test('a new month copies budgets once when loaded twice', () async {
      final db = await helper.database;
      await db.insert('budgets', {
        'user_id': user,
        'profile_id': 1,
        'category_id': food,
        'amount': 500,
        'month': 11,
        'year': 2026,
        'created_at': now.toIso8601String(),
        'updated_at': now.toIso8601String(),
      });
      final service = BudgetService();
      await Future.wait([
        service.getBudgets(user, 12, 2026, profileId: 1),
        service.getBudgets(user, 12, 2026, profileId: 1),
      ]);
      final rows = await db.query('budgets', where: 'month = 12');
      expect(rows, hasLength(1));
    });
  });

  group('removing a limit', () {
    final service = BudgetService();

    Future<void> limit(int category, int month, {int profile = 1}) =>
        service.saveBudget(
          Budget(
            userId: user,
            profileId: profile,
            categoryId: category,
            amount: 500,
            month: month,
            year: 2026,
          ),
        );

    Future<List<int?>> limits(int month, {int year = 2026}) async => [
      for (final b in await service.getBudgets(user, month, year, profileId: 1))
        if (b.categoryId != null) b.categoryId,
    ];

    test('keeps earlier months and other categories', () async {
      await limit(food, 10);
      await limit(travel, 10);
      await limits(11);
      await limits(12);
      await service.removeBudget(user, food, 11, 2026, profileId: 1);
      expect(await limits(10), [food, travel]);
      expect(await limits(11), [travel]);
      expect(await limits(12), [travel]);
    });

    test('of the only category does not come back', () async {
      await limit(food, 11);
      await limits(12);
      await service.removeBudget(user, food, 12, 2026, profileId: 1);
      expect(await limits(11), [food]);
      expect(await limits(12), isEmpty);
      expect(await limits(1, year: 2027), isEmpty);
      await limit(travel, 12);
      expect(await limits(12), [travel]);
      expect(await limits(1, year: 2027), [travel]);
    });

    test('leaves other profiles alone', () async {
      final db = await helper.database;
      final other = await db.insert('profiles', {
        'user_id': user,
        'name': 'Other',
      });
      await limit(food, 12);
      await limit(food, 12, profile: other);
      await service.removeBudget(user, food, 12, 2026, profileId: 1);
      final rows = await db.query('budgets', where: 'category_id IS NOT NULL');
      expect(rows.map((r) => r['profile_id']), [other]);
    });

    for (final close in [true, false]) {
      testWidgets(
        close ? 'by pressing X and saving' : 'by clearing the amount',
        (tester) async {
          Future<void> settle() async {
            for (var i = 0; i < 8; i++) {
              await tester.runAsync(
                () => Future<void>.delayed(const Duration(milliseconds: 20)),
              );
              await tester.pump(const Duration(milliseconds: 50));
            }
          }

          SharedPreferences.setMockInitialValues({});
          final budgets = (await tester.runAsync(() async {
            await limit(food, 12);
            await limit(travel, 12);
            return service.getBudgets(user, 12, 2026, profileId: 1);
          }))!;
          await tester.pumpWidget(
            ChangeNotifierProvider(
              create: (_) => ProfileProvider(),
              child: MaterialApp(
                home: SetBudgetScreen(
                  userId: user,
                  month: 12,
                  year: 2026,
                  existingBudgets: budgets,
                ),
              ),
            ),
          );
          await settle();
          expect(find.byType(TextField), findsNWidgets(2));
          final card = find
              .ancestor(of: find.text('Snacks'), matching: find.byType(Row))
              .first;
          if (close) {
            await tester.tap(
              find.descendant(
                of: card,
                matching: find.byIcon(Icons.close_rounded),
              ),
            );
          } else {
            await tester.enterText(
              find.descendant(of: card, matching: find.byType(TextField)),
              '',
            );
          }
          await tester.pump();
          await tester.tap(find.text('Save budget'));
          await settle();
          expect(await tester.runAsync(() => limits(12)), [travel]);
        },
      );
    }
  });

  // An overflow anywhere fails these.
  for (final (name, width, scale, brightness) in [
    ('a normal phone', 1080.0, 1.0, Brightness.light),
    ('a small phone with large text, dark', 840.0, 1.5, Brightness.dark),
  ]) {
    testWidgets('all four tabs fit on $name', (tester) async {
      await tester.runAsync(() async {
        await add('Milk at DMart', 60.5);
        await add('Petrol', 123456, category: travel);
        await add(
          'Last month',
          900,
          date: DateTime.now().subtract(const Duration(days: 32)),
        );
      });
      SharedPreferences.setMockInitialValues({});
      tester.view.physicalSize = Size(width, 2400);
      tester.view.devicePixelRatio = 2.625;
      tester.platformDispatcher.textScaleFactorTestValue = scale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      Future<void> settle() async {
        for (var i = 0; i < 10; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider(create: (_) => ProfileProvider()),
            ChangeNotifierProvider(create: (_) => ThemeProvider()),
            ChangeNotifierProvider(create: (_) => AppLockController()),
          ],
          child: MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: const HomeScreen(),
          ),
        ),
      );
      await settle();
      expect(find.text('Speak'), findsOneWidget);

      await tester.tap(find.text('Transactions'));
      await settle();
      await tester.enterText(find.byType(TextField), 'petrol');
      await tester.pump(const Duration(milliseconds: 300));
      await settle();
      expect(find.text('1 found · ₹1,23,456 spent'), findsOneWidget);

      await tester.drag(find.text('Petrol').last, const Offset(-600, 0));
      await tester.pumpAndSettle(const Duration(milliseconds: 50));
      await settle();
      expect(find.text('Deleted Petrol'), findsOneWidget);
      expect(find.text('0 found'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle();
      expect(find.text('1 found · ₹1,23,456 spent'), findsOneWidget);

      await tester.tap(find.text('Budget'));
      await settle();
      expect(find.text('No budget for this month'), findsOneWidget);
      await tester.tap(find.text('Profile'));
      await settle();
      expect(find.text('Reports & Loans'), findsOneWidget);
    });
  }
}
