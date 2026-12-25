import 'dart:io';

import 'package:expense_tracker_ai/database/database_helper.dart';
import 'package:expense_tracker_ai/database/services/transaction_service.dart';
import 'package:expense_tracker_ai/models/category.dart';
import 'package:expense_tracker_ai/providers/app_lock_controller.dart';
import 'package:expense_tracker_ai/providers/profile_provider.dart';
import 'package:expense_tracker_ai/screens/add_expense_screen.dart';
import 'package:expense_tracker_ai/services/app_lock_service.dart';
import 'package:expense_tracker_ai/services/expense_guesser.dart';
import 'package:expense_tracker_ai/services/shortcut_service.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _FakeLock extends AppLockService {
  @override
  Future<bool> isLockEnabled() async => true;

  @override
  Future<bool> authenticate({required String reason}) async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final helper = DatabaseHelper.instance;
  late Directory dir;

  setUpAll(() {
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfiNoIsolate;
  });

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('expense_quick_test');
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

  Future<List<Map<String, Object?>>> expenses(WidgetTester tester) =>
      db(tester, (db) => db.query('transactions'));

  Future<void> open(WidgetTester tester, Widget screen) async {
    tester.view.physicalSize = const Size(1080, 3000);
    tester.view.devicePixelRatio = 2.625;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ChangeNotifierProvider(
        create: (_) => ProfileProvider(),
        child: MaterialApp(
          theme: ThemeData(cardTheme: const CardThemeData(color: Colors.white)),
          home: Scaffold(
            body: Builder(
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
      ),
    );
    await tester.tap(find.text('Open'));
    await settle(tester);
  }

  Future<String> categoryName(WidgetTester tester, int id) => db(
    tester,
    (db) async =>
        (await db.query(
              'categories',
              where: 'category_id = ?',
              whereArgs: [id],
            )).single['name']
            as String,
  );

  Map<String, Object?> row({
    int category = 2,
    double amount = 40,
    String? note = 'Bus',
    int? payment = 1,
    DateTime? date,
    int split = 0,
    int profile = 1,
  }) => {
    'user_id': 1,
    'profile_id': profile,
    'category_id': category,
    'payment_method_id': payment,
    'amount': amount,
    'note': note,
    'is_split': split,
    'transaction_date': (date ?? DateTime.now()).toIso8601String(),
  };

  testWidgets('amount then category saves once, and can be undone', (
    tester,
  ) async {
    var undone = 0;
    final name = await categoryName(tester, 2);
    await open(
      tester,
      AddExpenseScreen(quickEntry: true, onUndone: () => undone++),
    );
    // The keyboard is already up, so typing needs no tap first.
    expect(tester.testTextInput.isVisible, isTrue);
    tester.testTextInput.enterText('120.5');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    // Next moves to the note.
    tester.testTextInput.enterText(' Something at Corner Shop ');
    await tester.pump();

    await tester.tap(find.text(name));
    await tester.tap(find.text(name), warnIfMissed: false);
    await settle(tester);
    final saved = (await expenses(tester)).single;
    expect(saved['amount'], 120.5);
    expect(saved['category_id'], 2);
    expect(saved['note'], 'Something at Corner Shop');
    expect(find.text('Open'), findsOneWidget);

    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(find.text('Undo'));
    await settle(tester);
    expect(await expenses(tester), isEmpty);
    expect(undone, 1);
  });

  testWidgets('a guessed category saves with Done and can be changed', (
    tester,
  ) async {
    await open(tester, const AddExpenseScreen(quickEntry: true));
    tester.testTextInput.enterText('30');
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pump();
    tester.testTextInput.enterText('Milk at DMart');
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    final saved = (await expenses(tester)).single;
    expect(saved['note'], 'Milk at DMart');
    expect(
      await categoryName(tester, saved['category_id']! as int),
      'Groceries',
    );
  });

  testWidgets('an earlier note fills in everything', (tester) async {
    await db(
      tester,
      (db) => db.insert('transactions', row(note: 'Pooja items at Ganesh')),
    );
    await open(tester, const AddExpenseScreen(quickEntry: true));
    tester.testTextInput.enterText('75');
    await tester.pump();
    await tester.tap(find.text('Pooja items at Ganesh'));
    await settle(tester);
    final saved = (await expenses(tester)).last;
    expect(saved['amount'], 75);
    expect(saved['note'], 'Pooja items at Ganesh');
    expect(saved['category_id'], 2);
  });

  testWidgets('a category without a note asks for the note', (tester) async {
    final name = await categoryName(tester, 2);
    await open(tester, const AddExpenseScreen(quickEntry: true));
    tester.testTextInput.enterText('60');
    await tester.pump();
    await tester.tap(find.text(name));
    await settle(tester);
    expect(await expenses(tester), isEmpty);
    tester.testTextInput.enterText('Lunch');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await settle(tester);
    final saved = (await expenses(tester)).single;
    expect(saved['note'], 'Lunch');
    expect(saved['category_id'], 2); // The chosen one, not a guess.
  });

  test('guesses the category from history first, then from words', () {
    Category category(int id, String name) =>
        Category(categoryId: id, userId: 1, name: name);
    final guesser = ExpenseGuesser(
      categories: [
        category(1, 'Food & Dining'),
        category(2, 'Transportation'),
        category(3, 'Groceries'),
        category(4, 'Personal Care'),
        category(5, 'Business'),
      ],
      past: const [
        PastNote('Shampoo at DMart', 4),
        PastNote('Coffee at Office', 5),
        PastNote('Gift for Ravi', 99), // Its category was removed.
      ],
    );
    expect(guesser.categoryFor('shampoo at dmart'), 4);
    expect(guesser.categoryFor('Milk at DMart'), 3);
    expect(guesser.categoryFor('Coffee at Starbucks'), 5);
    expect(guesser.categoryFor('tea'), 1);
    expect(guesser.categoryFor('Auto to station'), 2);
    expect(guesser.categoryFor('something at dmart'), 4);
    expect(guesser.categoryFor('Eggs'), 3);
    expect(guesser.categoryFor('Ravi'), isNull);
    expect(guesser.categoryFor('steak'), isNull); // Not "tea".
    expect(guesser.categoryFor(' '), isNull);

    expect(guesser.suggest('dm').map((p) => p.note), ['Shampoo at DMart']);
    expect(guesser.suggest('mart'), isEmpty);
    expect(guesser.suggest('', categoryId: 5).single.note, 'Coffee at Office');
  });

  testWidgets('category first waits for an amount', (tester) async {
    final name = await categoryName(tester, 2);
    await open(tester, const AddExpenseScreen(quickEntry: true));
    await tester.tap(find.text(name));
    await settle(tester);
    expect(await expenses(tester), isEmpty);

    tester.testTextInput.enterText('9');
    await tester.pump();
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect((await expenses(tester)).single['category_id'], 2);
  });

  testWidgets('details from AI are not saved by choosing a category', (
    tester,
  ) async {
    final name = await categoryName(tester, 2);
    await open(tester, const AddExpenseScreen(initialAmount: 50));
    expect(find.text('50'), findsOneWidget);
    await tester.tap(find.text(name).first);
    await settle(tester);
    expect(await expenses(tester), isEmpty);
    await tester.tap(find.text('Save Expense'));
    await settle(tester);
    expect((await expenses(tester)).single['category_id'], 2);
  });

  testWidgets('a repeat is saved with one tap', (tester) async {
    await db(tester, (db) async {
      for (var i = 1; i <= 2; i++) {
        await db.insert(
          'transactions',
          row(date: DateTime.now().subtract(Duration(days: i))),
        );
      }
    });
    await open(tester, const AddExpenseScreen(quickEntry: true));
    await tester.tap(find.textContaining('Bus'));
    await settle(tester);
    final all = await expenses(tester);
    expect(all, hasLength(3));
    expect(all.last['note'], 'Bus');
    expect(all.last['amount'], 40);
    expect(all.last['category_id'], 2);
    expect(all.last['payment_method_id'], 1);
    expect(
      DateTime.parse(all.last['transaction_date'] as String).day,
      DateTime.now().day,
    );
  });

  testWidgets('typing works straight after unlocking', (tester) async {
    final lock = AppLockController(service: _FakeLock());
    addTearDown(lock.dispose);
    tester.view.physicalSize = const Size(1080, 3000);
    addTearDown(tester.view.reset);
    await tester.runAsync(() => lock.ready);
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: lock),
          ChangeNotifierProvider(create: (_) => ProfileProvider()),
        ],
        child: MaterialApp(
          theme: ThemeData(cardTheme: const CardThemeData(color: Colors.white)),
          home: Consumer<AppLockController>(
            builder: (_, lock, child) =>
                ExcludeFocus(excluding: lock.isLocked, child: child!),
            child: const AddExpenseScreen(quickEntry: true),
          ),
        ),
      ),
    );
    await settle(tester);
    expect(tester.testTextInput.isVisible, isFalse);
    await tester.runAsync(lock.unlock);
    await settle(tester);
    expect(tester.testTextInput.isVisible, isTrue);
  });

  test('repeats leave out one-offs, splits, old and other profiles', () async {
    final db = await helper.database;
    final now = DateTime(2026, 12, 25, 12);
    final recent = now.subtract(const Duration(days: 3));
    Future<void> add(Map<String, Object?> values, [int times = 2]) async {
      for (var i = 0; i < times; i++) {
        await db.insert('transactions', values);
      }
    }

    await add(row(note: 'Bus', date: recent));
    await add(row(note: ' bus ', date: recent), 1);
    await add(row(note: null, amount: 15, date: recent));
    await add(row(note: 'Once', date: recent), 1);
    await add(row(note: 'Split', split: 1, date: recent));
    await add(row(note: 'Old', date: DateTime(2026, 1, 1)));
    await add(row(note: 'Removed', category: 5, date: recent));
    await db.update('categories', {'is_active': 0}, where: 'category_id = 5');
    await add(row(note: 'Other', profile: 2, date: recent));

    final repeats = await TransactionService().getRepeatExpenses(
      1,
      profileId: 1,
      now: now,
    );
    expect(repeats.map((r) => r.amount), [40, 15]);
    expect(repeats.first.note?.trim().toLowerCase(), 'bus');
    expect(repeats.last.note, isNull);
  });

  test('the shortcut opens the add screen once per use', () async {
    const channel = MethodChannel('expense_tracker_ai/shortcuts');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var requested = true;
    messenger.setMockMethodCallHandler(channel, (_) async {
      final value = requested;
      requested = false;
      return value;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    var opened = 0;
    const service = ShortcutService();
    service.listen(() => opened++);
    await pumpEventQueue();
    expect(opened, 1);

    Future<void> use() => messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(const MethodCall('addExpense')),
      (_) {},
    );
    await use();
    await pumpEventQueue();
    expect(opened, 1);
    requested = true;
    await use();
    await pumpEventQueue();
    expect(opened, 2);
    service.stop();
  });
}
